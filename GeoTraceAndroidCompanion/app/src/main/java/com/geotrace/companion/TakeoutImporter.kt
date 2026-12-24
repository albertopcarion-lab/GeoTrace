package com.geotrace.companion

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import org.apache.commons.compress.archivers.zip.ZipFile
import java.io.FileInputStream
import java.time.Instant
import java.time.format.DateTimeFormatter

/** Reads locations and dates from Google Takeout photo sidecars, in .zip files or an unzipped folder. */
object TakeoutImporter {
    @Serializable
    private data class Sidecar(
        val title: String? = null,
        val photoTakenTime: Taken? = null,
        val geoData: Geo? = null,
        val geoDataExif: Geo? = null,
        val favorited: Boolean = false
    )

    @Serializable
    private data class Taken(val timestamp: String? = null)

    @Serializable
    private data class Geo(val latitude: Double = 0.0, val longitude: Double = 0.0) {
        /** Takeout writes 0,0 when a location is unknown. */
        val isValid get() = latitude != 0.0 || longitude != 0.0
    }

    private val json = Json { ignoreUnknownKeys = true; coerceInputValues = true }
    private val videoExtensions = setOf("mp4", "mov", "m4v", "3gp", "mkv", "webm")

    /** Returns null for anything that isn't a geotagged photo or video sidecar. */
    fun parseSidecar(text: String, fileName: String): PhotoPointDto? {
        val sidecar = runCatching { json.decodeFromString<Sidecar>(text) }.getOrNull() ?: return null
        val geo = listOfNotNull(sidecar.geoDataExif, sidecar.geoData).firstOrNull { it.isValid } ?: return null
        val seconds = sidecar.photoTakenTime?.timestamp?.toLongOrNull() ?: return null
        val title = sidecar.title ?: fileName
        val isVideo = title.substringAfterLast('.', "").lowercase() in videoExtensions
        return PhotoPointDto(
            // Same ID scheme as the iPhone app, so importing Takeout in both places doesn't double up
            id = "takeout:$title:$seconds",
            source = "googleTakeout",
            kind = if (isVideo) "video" else "photo",
            timestamp = DateTimeFormatter.ISO_INSTANT.format(Instant.ofEpochSecond(seconds)),
            latitude = geo.latitude,
            longitude = geo.longitude,
            isFavorite = sidecar.favorited
        )
    }

    suspend fun importZips(
        resolver: ContentResolver,
        uris: List<Uri>,
        onProgress: (read: Int, geotagged: Int) -> Unit
    ): List<PhotoPointDto> = withContext(Dispatchers.IO) {
        val points = mutableListOf<PhotoPointDto>()
        var read = 0
        for (uri in uris) {
            val descriptor = resolver.openFileDescriptor(uri, "r") ?: error("Could not open the zip.")
            descriptor.use { pfd ->
                val channel = FileInputStream(pfd.fileDescriptor).channel
                ZipFile.builder().setSeekableByteChannel(channel).get().use { zip ->
                    for (entry in zip.entries) {
                        ensureActive()
                        if (entry.isDirectory || !entry.name.endsWith(".json", ignoreCase = true)) continue
                        val text = zip.getInputStream(entry).use { it.readBytes().decodeToString() }
                        parseSidecar(text, entry.name.substringAfterLast('/'))?.let(points::add)
                        if (++read % 250 == 0) onProgress(read, points.size)
                    }
                }
            }
        }
        onProgress(read, points.size)
        points
    }

    suspend fun importFolder(
        resolver: ContentResolver,
        tree: Uri,
        onProgress: (read: Int, geotagged: Int) -> Unit
    ): List<PhotoPointDto> = withContext(Dispatchers.IO) {
        val points = mutableListOf<PhotoPointDto>()
        var read = 0
        val folders = ArrayDeque(listOf(DocumentsContract.getTreeDocumentId(tree)))
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE
        )
        while (folders.isNotEmpty()) {
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, folders.removeFirst())
            resolver.query(children, columns, null, null, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    ensureActive()
                    val id = cursor.getString(0)
                    val name = cursor.getString(1).orEmpty()
                    if (cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) {
                        folders.add(id)
                    } else if (name.endsWith(".json", ignoreCase = true)) {
                        val text = resolver.openInputStream(DocumentsContract.buildDocumentUriUsingTree(tree, id))
                            ?.use { it.readBytes().decodeToString() } ?: continue
                        parseSidecar(text, name)?.let(points::add)
                        if (++read % 100 == 0) onProgress(read, points.size)
                    }
                }
            }
        }
        onProgress(read, points.size)
        points
    }
}
