package io.github.cliophate.paper.data.auth

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.api.PaperJson
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.SerializationStrategy
import kotlinx.serialization.Serializable

/** A null token means the server has no login. */
@Serializable
data class Credential(val server: String, val token: String?)

/** Kept while the browser is open, because Android may stop Paper in the meantime. */
@Serializable
data class PendingSignIn(val server: String, val verifier: String, val state: String, val expiresAt: Long)

interface CredentialVault {
    suspend fun load(): Credential?
    suspend fun save(credential: Credential)
    suspend fun loadPending(): PendingSignIn?
    suspend fun savePending(pending: PendingSignIn?)
    suspend fun clear()
}

/** Authenticated encryption with a key that never leaves its provider. */
class Sealer(private val key: () -> SecretKey) {
    fun seal(plain: ByteArray, context: String): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(context.toByteArray())
        val sealed = cipher.doFinal(plain)
        return byteArrayOf(cipher.iv.size.toByte()) + cipher.iv + sealed
    }

    fun open(sealed: ByteArray, context: String): ByteArray {
        val size = sealed.firstOrNull()?.toInt() ?: 0
        if (size !in 12..16 || sealed.size <= size + 1) throw GeneralSecurityException("Malformed credential file")
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 1, size))
        cipher.updateAAD(context.toByteArray())
        return cipher.doFinal(sealed, size + 1, sealed.size - size - 1)
    }

    companion object {
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val PROVIDER = "AndroidKeyStore"
        private const val ALIAS = "paper-credentials"

        fun androidKeystore() = Sealer {
            val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
            store.getKey(ALIAS, null) as? SecretKey ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).run {
                init(
                    KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256)
                        .build(),
                )
                generateKey()
            }
        }
    }
}

class FileCredentialVault(private val directory: File, private val sealer: Sealer) : CredentialVault {
    constructor(context: Context) : this(File(context.noBackupFilesDir, "session"), Sealer.androidKeystore())

    override suspend fun load() = read(SESSION, Credential.serializer())
    override suspend fun save(credential: Credential) = write(SESSION, Credential.serializer(), credential)
    override suspend fun loadPending() = read(PENDING, PendingSignIn.serializer())

    override suspend fun savePending(pending: PendingSignIn?) {
        if (pending == null) withContext(Dispatchers.IO) { file(PENDING).delete() }
        else write(PENDING, PendingSignIn.serializer(), pending)
    }

    override suspend fun clear() = withContext(Dispatchers.IO) {
        file(SESSION).delete()
        file(PENDING).delete()
    }

    private fun file(name: String) = AtomicFile(File(directory, name))

    private suspend fun <T> read(name: String, serializer: DeserializationStrategy<T>): T? = withContext(Dispatchers.IO) {
        val sealed = try {
            file(name).readFully()
        } catch (_: FileNotFoundException) {
            return@withContext null
        } catch (_: IOException) {
            throw PaperError.Storage()
        }
        try {
            PaperJson.decodeFromString(serializer, sealer.open(sealed, name).decodeToString())
        } catch (_: GeneralSecurityException) {
            // A restored device or a cleared keystore leaves a file no key can open.
            file(name).delete()
            null
        } catch (_: IllegalArgumentException) {
            file(name).delete()
            null
        }
    }

    private suspend fun <T> write(name: String, serializer: SerializationStrategy<T>, value: T) = withContext(Dispatchers.IO) {
        try {
            directory.mkdirs()
            val sealed = sealer.seal(PaperJson.encodeToString(serializer, value).toByteArray(), name)
            val target = file(name)
            val stream = target.startWrite()
            try {
                stream.write(sealed)
                target.finishWrite(stream)
            } catch (error: IOException) {
                target.failWrite(stream)
                throw error
            }
        } catch (_: GeneralSecurityException) {
            throw PaperError.Storage()
        } catch (_: IOException) {
            throw PaperError.Storage()
        }
    }

    private companion object {
        const val SESSION = "credential"
        const val PENDING = "sign-in"
    }
}
