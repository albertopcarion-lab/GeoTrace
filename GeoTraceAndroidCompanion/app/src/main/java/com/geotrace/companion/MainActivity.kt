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
import kotlinx.coroutines.launch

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

    var status by remember { mutableStateOf("Ready to scan S23 Ultra local albums & Google Takeout metadata.") }
    var isScanning by remember { mutableStateOf(false) }
    var points by remember { mutableStateOf<List<PhotoPointDto>>(emptyList()) }

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { granted ->
        val ok = granted.values.any { it }
        if (!ok) {
            status = "Media & location permissions are needed to read EXIF GPS."
            return@rememberLauncherForActivityResult
        }
        scope.launch {
            isScanning = true
            val found = MediaStoreScanner.scanAllMedia(context.contentResolver) { scanned, geo ->
                status = "Scanned $scanned items · $geo geotagged..."
            }
            points = found
            status = "Found ${found.size} geotagged photos & videos on device."
            isScanning = false
        }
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
                        enabled = !isScanning,
                        onClick = {
                            val perms = buildList {
                                if (Build.VERSION.SDK_INT >= 33) {
                                    add(Manifest.permission.READ_MEDIA_IMAGES)
                                    add(Manifest.permission.READ_MEDIA_VIDEO)
                                }
                                add(Manifest.permission.ACCESS_MEDIA_LOCATION)
                            }.toTypedArray()
                            permissionLauncher.launch(perms)
                        }
                    ) {
                        Text(if (isScanning) "Scanning..." else "Scan Local Albums")
                    }
                }
            }

            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("2. Google Photos (Takeout / Picker)", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Because Google retired full-library API read access in March 2025, older cloud-only S23U photos can be backfilled via Google Takeout .json sidecars directly in GeoTrace iOS/Mac.",
                        style = MaterialTheme.typography.bodySmall
                    )
                }
            }

            Text(status, style = MaterialTheme.typography.bodyMedium)

            Spacer(modifier = Modifier.weight(1f))

            Button(
                modifier = Modifier.fillMaxWidth(),
                enabled = points.isNotEmpty() && !isScanning,
                onClick = {
                    val file = GeoTraceExporter.writeBundle(context.cacheDir, points)
                    onShareBundle(file)
                }
            ) {
                Text("Export .geotrace.json (${points.size} geotags)")
            }
        }
    }
}
