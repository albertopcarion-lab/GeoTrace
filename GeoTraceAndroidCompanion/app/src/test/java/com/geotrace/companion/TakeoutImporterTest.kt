package com.geotrace.companion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TakeoutImporterTest {
    @Test
    fun fallsBackToGeoDataWhenExifIsZero() {
        val point = TakeoutImporter.parseSidecar(
            """{"title":"a.MP4","description":"","photoTakenTime":{"timestamp":"1500000000","formatted":"x"},
               "geoData":{"latitude":48.85,"longitude":2.35,"altitude":0.0},"geoDataExif":{"latitude":0.0,"longitude":0.0}}""",
            "a.MP4.supplemental-metadata.json"
        )!!
        assertEquals("takeout:a.MP4:1500000000", point.id)
        assertEquals("video", point.kind)
        assertEquals("2017-07-14T02:40:00Z", point.timestamp)
        assertEquals(48.85, point.latitude, 0.0)
    }

    @Test
    fun ignoresAlbumsAndUngeotaggedPhotos() {
        assertNull(TakeoutImporter.parseSidecar("""{"title":"Album"}""", "metadata.json"))
        assertNull(TakeoutImporter.parseSidecar("""{"photoTakenTime":{"timestamp":"1"},"geoData":{"latitude":0,"longitude":0}}""", "b"))
        assertNull(TakeoutImporter.parseSidecar("not json", "c"))
    }
}
