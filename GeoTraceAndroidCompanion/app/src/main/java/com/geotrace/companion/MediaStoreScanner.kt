package com.geotrace.companion

import android.content.ContentResolver
import android.content.ContentUris
import android.media.MediaMetadataRetriever
import android.os.Build
import android.provider.MediaStore
import androidx.exifinterface.media.ExifInterface
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.time.Instant
import java.time.format.DateTimeFormatter

@Serializable
data class PhotoPointDto(
    val id: String,
    val source: String,
    val kind: String,
    val timestamp: String,
    val latitude: Double,
    val longitude: Double,
    val isFavorite: Boolean = false,
    val durationSeconds: Double? = null
)

@Serializable
data class ExternalGeoTraceBundleDto(
    val schemaVersion: Int = 1,
    val deviceName: String = Build.MODEL ?: "Samsung S23 Ultra",
    val exportedAt: String = DateTimeFormatter.ISO_INSTANT.format(Instant.now()),
    val points: List<PhotoPointDto>
)

/**
 * Fast local album scanner for Samsung S23 Ultra.
 * Reads only EXIF GPS coordinates and timestamps via MediaStore + ExifInterface
 * without copying full-resolution photos or videos.
 */
object MediaStoreScanner {
    suspend fun scanAllMedia(
        contentResolver: ContentResolver,
        onProgress: (scanned: Int, geotagged: Int) -> Unit
    ): List<PhotoPointDto> = withContext(Dispatchers.IO) {
        val points = mutableListOf<PhotoPointDto>()
        var scanned = 0

        // 1. Scan Photos
        val imgProjection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.IS_FAVORITE
        )
        contentResolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            imgProjection,
            null,
            null,
            "${MediaStore.Images.Media.DATE_TAKEN} ASC"
        )?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val dateCol = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
            val favCol = cursor.getColumnIndex(MediaStore.Images.Media.IS_FAVORITE)

            while (cursor.moveToNext()) {
                scanned++
                val id = cursor.getLong(idCol)
                val dateTakenMs = cursor.getLong(dateCol)
                val isFav = favCol >= 0 && cursor.getInt(favCol) == 1
                val baseUri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                val uri = MediaStore.setRequireOriginal(baseUri)

                val latLong = runCatching {
                    contentResolver.openInputStream(uri)?.use { stream ->
                        ExifInterface(stream).latLong
                    }
                }.getOrNull()

                if (latLong != null && !(latLong[0] == 0.0 && latLong[1] == 0.0) && dateTakenMs > 0) {
                    points.add(
                        PhotoPointDto(
                            id = "android:img:$id",
                            source = "androidCompanion",
                            kind = "photo",
                            timestamp = DateTimeFormatter.ISO_INSTANT.format(Instant.ofEpochMilli(dateTakenMs)),
                            latitude = latLong[0],
                            longitude = latLong[1],
                            isFavorite = isFav
                        )
                    )
                }
                if (scanned % 250 == 0) onProgress(scanned, points.size)
            }
        }

        // 2. Scan Videos (ISO 6709 location metadata)
        val vidProjection = arrayOf(
            MediaStore.Video.Media._ID,
            MediaStore.Video.Media.DATE_TAKEN,
            MediaStore.Video.Media.DURATION,
            MediaStore.Video.Media.IS_FAVORITE
        )
        contentResolver.query(
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
            vidProjection,
            null,
            null,
            "${MediaStore.Video.Media.DATE_TAKEN} ASC"
        )?.use { cursor ->
            val idCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media._ID)
            val dateCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DATE_TAKEN)
            val durCol = cursor.getColumnIndexOrThrow(MediaStore.Video.Media.DURATION)
            val favCol = cursor.getColumnIndex(MediaStore.Video.Media.IS_FAVORITE)

            while (cursor.moveToNext()) {
                scanned++
                val id = cursor.getLong(idCol)
                val dateTakenMs = cursor.getLong(dateCol)
                val durationSec = cursor.getLong(durCol) / 1000.0
                val isFav = favCol >= 0 && cursor.getInt(favCol) == 1
                val uri = MediaStore.setRequireOriginal(
                    ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)
                )

                val isoLoc = runCatching {
                    val retriever = MediaMetadataRetriever()
                    try {
                        contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
                            retriever.setDataSource(pfd.fileDescriptor)
                            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION)
                        }
                    } finally {
                        retriever.release()
                    }
                }.getOrNull()

                val parsed = parseIso6709(isoLoc)
                if (parsed != null && dateTakenMs > 0) {
                    points.add(
                        PhotoPointDto(
                            id = "android:vid:$id",
                            source = "androidCompanion",
                            kind = "video",
                            timestamp = DateTimeFormatter.ISO_INSTANT.format(Instant.ofEpochMilli(dateTakenMs)),
                            latitude = parsed.first,
                            longitude = parsed.second,
                            isFavorite = isFav,
                            durationSeconds = durationSec
                        )
                    )
                }
                if (scanned % 100 == 0) onProgress(scanned, points.size)
            }
        }

        onProgress(scanned, points.size)
        points
    }

    private fun parseIso6709(raw: String?): Pair<Double, Double>? {
        if (raw.isNullOrBlank()) return null
        val regex = Regex("""([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)""")
        val match = regex.find(raw) ?: return null
        val lat = match.groupValues[1].toDoubleOrNull() ?: return null
        val lon = match.groupValues[2].toDoubleOrNull() ?: return null
        if (lat == 0.0 && lon == 0.0) return null
        return lat to lon
    }
}

object GeoTraceExporter {
    private val json = Json { prettyPrint = false; encodeDefaults = true }

    fun writeBundle(cacheDir: File, points: List<PhotoPointDto>): File {
        val dir = File(cacheDir, "exports").apply { mkdirs() }
        val outFile = File(dir, "s23ultra-geotags.geotrace.json")
        val bundle = ExternalGeoTraceBundleDto(points = points)
        outFile.writeText(json.encodeToString(bundle))
        return outFile
    }
}
