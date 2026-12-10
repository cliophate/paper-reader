export function indexedDatabase(name: string, upgrade: (db: IDBDatabase) => void) {
  let connection: Promise<IDBDatabase> | undefined
  return () => {
    if (connection) return connection
    const opening = new Promise<IDBDatabase>((resolve, reject) => {
      const request = indexedDB.open(name, 1)
      request.onupgradeneeded = () => upgrade(request.result)
      request.onerror = () => reject(request.error)
      request.onsuccess = () => {
        const db = request.result
        const close = () => {
          db.close()
          if (connection === opening) connection = undefined
        }
        db.onclose = close
        db.onerror = close
        db.onversionchange = close
        resolve(db)
      }
    }).catch(error => {
      connection = undefined
      throw error
    })
    connection = opening
    return opening
  }
}
