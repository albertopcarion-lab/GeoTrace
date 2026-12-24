package com.geotrace.companion

import android.Manifest
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme {
                CompanionScreen(
                    onShareBundle = { file ->
                        val uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            file
                        )
                        val shareIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "application/json"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(Intent.createChooser(shareIntent, "Send .geotrace.json to iPhone / Mac"))
                    }
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CompanionScreen(
    onShareBundle: (java.io.File) -> Unit
) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()

    var status by remember { mutableStateOf("Scan this phone, add Google Takeout, or both. Then export.") }
    var isWorking by remember { mutableStateOf(false) }
    var points by remember { mutableStateOf<List<PhotoPointDto>>(emptyList()) }

    /** Runs one source and merges what it finds with what is already collected. */
    fun collect(label: String, read: suspend ((Int, Int) -> Unit) -> List<PhotoPointDto>) {
        if (isWorking) return
        isWorking = true
        scope.launch {
            try {
                val found = read { done, geo -> status = "$label: $done read, $geo geotagged..." }
                points = (points + found).distinctBy { it.id }
                status = if (found.isEmpty()) "$label: no geotags found."
                else "$label: ${found.size} geotags. ${points.size} ready to export."
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                status = "$label failed: ${e.message ?: "unknown error"}"
            } finally {
                isWorking = false
            }
        }
    }

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { granted ->
        when {
            granted[Manifest.permission.ACCESS_MEDIA_LOCATION] != true ->
                status = "Allow access to photo locations in Settings, then scan again."
            granted.none { it.key != Manifest.permission.ACCESS_MEDIA_LOCATION && it.value } ->
                status = "Allow access to all photos and videos in Settings, then scan again."
            else -> collect("Phone scan") { MediaStoreScanner.scanAllMedia(context.contentResolver, it) }
        }
    }
    val zipLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) collect("Takeout") { TakeoutImporter.importZips(context.contentResolver, uris, it) }
    }
    val folderLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) collect("Takeout") { TakeoutImporter.importFolder(context.contentResolver, uri, it) }
    }

    Scaffold(
        topBar = { TopAppBar(title = { Text("GeoTrace Companion (S23U)") }) }
    ) { padding ->
        Column(
            modifier = Modifier
                .padding(padding)
                .padding(20.dp)
                .fillMaxSize(),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("1. Local Album Geotags", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Reads EXIF GPS + timestamps directly from your S23 Ultra camera roll without copying full photos.",
                        style = MaterialTheme.typography.bodySmall
                    )
                    Button(
                        enabled = !isWorking,
                        onClick = {
                            val perms = buildList {
                                if (Build.VERSION.SDK_INT >= 33) {
                                    add(Manifest.permission.READ_MEDIA_IMAGES)
                                    add(Manifest.permission.READ_MEDIA_VIDEO)
                                } else {
                                    add(Manifest.permission.READ_EXTERNAL_STORAGE)
                                }
                                add(Manifest.permission.ACCESS_MEDIA_LOCATION)
                            }.toTypedArray()
                            permissionLauncher.launch(perms)
                        }
                    ) {
                        Text("Scan Local Albums")
                    }
                }
            }

            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("2. Google Photos (Takeout)", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "For older photos that are only in the cloud. Request Google Photos at takeout.google.com, " +
                            "then pick the .zip files here. No need to unzip.",
                        style = MaterialTheme.typography.bodySmall
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            enabled = !isWorking,
                            onClick = {
                                zipLauncher.launch(arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream"))
                            }
                        ) { Text("Choose Zips") }
                        OutlinedButton(enabled = !isWorking, onClick = { folderLauncher.launch(null) }) {
                            Text("Choose Folder")
                        }
                    }
                }
            }

            if (isWorking) LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            Text(status, style = MaterialTheme.typography.bodyMedium)

            Spacer(modifier = Modifier.weight(1f))

            Button(
                modifier = Modifier.fillMaxWidth(),
                enabled = points.isNotEmpty() && !isWorking,
                onClick = {
                    scope.launch {
                        val file = withContext(Dispatchers.IO) { GeoTraceExporter.writeBundle(context.cacheDir, points) }
                        onShareBundle(file)
                    }
                }
            ) {
                Text("Export .geotrace.json (${points.size} geotags)")
            }
        }
    }
}
