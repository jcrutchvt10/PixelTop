package com.androidex.companion

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CompanionLogicTest {

    @Test
    fun `shouldSendIcon updates when hash changes even if package was previously known`() {
        val knownPkgs = setOf("com.example.app")
        val knownHashes = mapOf("com.example.app" to "hash_v1")

        assertFalse(
            AppCatalogBridge.shouldSendIcon("com.example.app", "hash_v1", knownPkgs, knownHashes),
        )
        assertTrue(
            AppCatalogBridge.shouldSendIcon("com.example.app", "hash_v2", knownPkgs, knownHashes),
        )
        assertFalse(
            AppCatalogBridge.shouldSendIcon("com.example.app", null, knownPkgs, knownHashes),
        )
        assertFalse(
            AppCatalogBridge.shouldSendIcon("com.example.legacy", "h1", setOf("com.example.legacy"), emptyMap()),
        )
        assertTrue(
            AppCatalogBridge.shouldSendIcon("com.example.newapp", "h1", knownPkgs, knownHashes),
        )
    }

    @Test
    fun `isAllowedHostUrl permits loopback ws and any wss, blocks remote cleartext ws`() {
        assertTrue(CompanionPrefs.isAllowedHostUrl("ws://127.0.0.1:18765"))
        assertTrue(CompanionPrefs.isAllowedHostUrl("ws://localhost:18765"))
        assertTrue(CompanionPrefs.isAllowedHostUrl("wss://192.168.1.10:18765"))

        assertFalse(CompanionPrefs.isAllowedHostUrl("ws://192.168.1.10:18765"))
        assertFalse(CompanionPrefs.isAllowedHostUrl("http://127.0.0.1:18765"))
        assertFalse(CompanionPrefs.isAllowedHostUrl(""))
        assertFalse(CompanionPrefs.isAllowedHostUrl("not a url"))
    }
}
