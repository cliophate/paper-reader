package io.github.cliophate.paper.ui.signin

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import io.github.cliophate.paper.data.auth.SessionState
import io.github.cliophate.paper.ui.common.PaperIcons
import io.github.cliophate.paper.ui.theme.LocalPaperPalette

@Composable
fun SignInScreen(
    state: SessionState.SignedOut,
    onConnect: (address: String) -> Unit,
    onConnectWithToken: (address: String, token: String) -> Unit,
    onOpenApproval: (url: String) -> Unit,
    onCancel: () -> Unit,
    onReconnect: () -> Unit,
    onDisconnect: () -> Unit,
) {
    var address by rememberSaveable(state.address) { mutableStateOf(state.address) }
    var showToken by rememberSaveable { mutableStateOf(false) }
    // A pasted token stays in memory only. It must not reach the saved instance state.
    var token by remember { mutableStateOf("") }
    val editable = !state.working && state.approvalUrl == null && !state.canReconnect
    val submit = {
        if (editable && address.isNotBlank()) {
            if (showToken && token.isNotBlank()) onConnectWithToken(address, token) else onConnect(address)
        }
    }

    Surface(color = MaterialTheme.colorScheme.background, modifier = Modifier.fillMaxSize()) {
        Box(Modifier.safeDrawingPadding().verticalScroll(rememberScrollState()), contentAlignment = Alignment.TopCenter) {
            Column(
                Modifier.widthIn(max = 420.dp).fillMaxWidth().padding(horizontal = 24.dp, vertical = 64.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                Text(
                    "Paper",
                    style = MaterialTheme.typography.displaySmall,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.semantics { heading() },
                )
                OutlinedTextField(
                    value = address,
                    onValueChange = { address = it },
                    enabled = editable,
                    singleLine = true,
                    label = { Text("Server address") },
                    placeholder = { Text("https://paper.example.org") },
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
                        keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go,
                    ),
                    keyboardActions = KeyboardActions(onGo = { submit() }),
                    modifier = Modifier.fillMaxWidth().testTag("server-address"),
                )

                if (editable) {
                    TokenOption(showToken, token, { showToken = !showToken }, { token = it }, submit)
                }

                state.issue?.let {
                    Text(
                        it,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }

                when {
                    state.working -> Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        Text("Connecting")
                    }

                    state.approvalUrl != null -> {
                        Text("Approve Paper for Android in your browser. The request lasts five minutes.")
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            AccentButton("Open browser") { onOpenApproval(state.approvalUrl) }
                            OutlinedButton(onCancel) { Text("Cancel") }
                        }
                    }

                    state.canReconnect -> Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        AccentButton("Reconnect", onClick = onReconnect)
                        OutlinedButton(onDisconnect) { Text("Disconnect") }
                    }

                    else -> AccentButton("Connect", enabled = address.isNotBlank(), onClick = submit)
                }
            }
        }
    }
}

@Composable
private fun TokenOption(
    open: Boolean, token: String, onToggle: () -> Unit, onToken: (String) -> Unit, onSubmit: () -> Unit,
) = Column {
    TextButton(onToggle, contentPadding = ButtonDefaults.TextButtonWithIconContentPadding) {
        Text("Use an app token instead")
        Icon(PaperIcons.ChevronDown, null, Modifier.padding(start = 6.dp).size(18.dp).rotate(if (open) 180f else 0f))
    }
    AnimatedVisibility(open) {
        Column {
            OutlinedTextField(
                value = token,
                onValueChange = onToken,
                singleLine = true,
                label = { Text("Paper app token") },
                visualTransformation = PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(
                    autoCorrectEnabled = false, keyboardType = KeyboardType.Password, imeAction = ImeAction.Go,
                ),
                keyboardActions = KeyboardActions(onGo = { onSubmit() }),
                modifier = Modifier.fillMaxWidth().testTag("app-token").semantics { contentType = ContentType.Password },
            )
            Spacer(Modifier.height(4.dp))
            Text(
                "Create one in Paper on the web under Settings > Access.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun AccentButton(text: String, enabled: Boolean = true, onClick: () -> Unit) {
    val palette = LocalPaperPalette.current
    Button(
        onClick,
        enabled = enabled,
        colors = ButtonDefaults.buttonColors(containerColor = palette.accent, contentColor = palette.accentInk),
    ) { Text(text) }
}
