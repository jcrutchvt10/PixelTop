package com.androidex.companion

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/**
 * Contract test for the host <-> companion wire protocol.
 *
 * The fixtures under `protocol/fixtures/` are the single source of truth for
 * frame shapes. This suite and the host's `test/protocol_contract_test.dart`
 * replay the *same* files, so a field renamed on one side fails on that side
 * instead of showing up as an empty string in the running app months later.
 *
 * Run from `companion/`: `.\gradlew.bat :app:testDebugUnitTest`.
 */
class ProtocolContractTest {

    private val fixturesDir: File = findFixturesDir()
    private val manifest: JSONObject = readJson(File(fixturesDir, "manifest.json"))
    private val manifestVersion: Int = manifest.getInt("version")
    private val messages: List<JSONObject> =
        manifest.getJSONArray("messages").let { array ->
            (0 until array.length()).map { array.getJSONObject(it) }
        }

    /**
     * Deep JSON equality on public API only. The android-37 test stub no
     * longer carries JSONObject.similar(), so keep this self-contained.
     */
    private fun jsonEqual(a: JSONObject, b: JSONObject): Boolean {
        val aKeys = a.keys().asSequence().toSet()
        val bKeys = b.keys().asSequence().toSet()
        if (aKeys != bKeys) return false
        return aKeys.all { k -> jsonValueEqual(a.get(k), b.get(k)) }
    }

    private fun jsonValueEqual(x: Any?, y: Any?): Boolean = when {
        x is JSONObject && y is JSONObject -> jsonEqual(x, y)
        x is JSONArray && y is JSONArray -> x.length() == y.length() &&
            (0 until x.length()).all { jsonValueEqual(x.get(it), y.get(it)) }
        x is Number && y is Number -> x.toDouble() == y.toDouble()
        else -> x == y
    }

    /** Walks up from the Gradle working directory so the test survives layout changes. */
    private fun findFixturesDir(): File {
        var dir: File? = File("").absoluteFile
        while (dir != null) {
            val candidate = File(dir, "protocol/fixtures/manifest.json")
            if (candidate.isFile) return candidate.parentFile!!
            dir = dir.parentFile
        }
        fail("could not find protocol/fixtures/manifest.json above ${File("").absolutePath}")
        error("unreachable")
    }

    private fun readJson(file: File): JSONObject {
        assertTrue("missing fixture ${file.path}", file.isFile)
        return JSONObject(file.readText())
    }

    private fun describe(file: String, field: String, expected: String, actual: Any?) {
        fail("$file field \"$field\": expected $expected, got ${actual?.javaClass?.simpleName} ($actual)")
    }

    /** Mirrors `checkKind` in the Dart suite on purpose: two independent implementations. */
    private fun checkKind(file: String, field: String, value: Any?, kind: String) {
        when (kind) {
            "string" -> if (value !is String) describe(file, field, kind, value)
            "int" -> if (value !is Int && value !is Long) describe(file, field, kind, value)
            "number" -> if (value !is Number) describe(file, field, kind, value)
            "bool" -> if (value !is Boolean) describe(file, field, kind, value)
            "string[]" -> {
                if (value !is JSONArray) describe(file, field, kind, value)
                val array = value as JSONArray
                for (i in 0 until array.length()) {
                    if (array.get(i) !is String) {
                        fail("$file field \"$field\"[$i]: expected string, got ${array.get(i)?.javaClass?.simpleName}")
                    }
                }
            }
            "object" -> if (value !is JSONObject) describe(file, field, kind, value)
            "object[]" -> {
                if (value !is JSONArray) describe(file, field, kind, value)
                val array = value as JSONArray
                for (i in 0 until array.length()) {
                    if (array.get(i) !is JSONObject) {
                        fail("$file field \"$field\"[$i]: expected object, got ${array.get(i)?.javaClass?.simpleName}")
                    }
                }
            }
            else -> fail("unknown kind \"$kind\" in the manifest")
        }
    }

    private fun JSONObject.asKindMap(): Map<String, String> =
        keys().asSequence().associateWith { getString(it) }

    @Test
    fun `manifest version matches the compiled-in protocol version`() {
        assertEquals(manifestVersion, Protocol.VERSION)
    }

    @Test
    fun `manifest declares every fixture file and nothing extra`() {
        val onDisk = fixturesDir
            .listFiles { file -> file.isFile && file.name.endsWith(".json") }
            .orEmpty()
            .map { it.name }
            .filter { it != "manifest.json" }
            .toSet()
        val declared = messages.map { it.getString("fixture") }.toSet()

        assertEquals("manifest lists fixtures that do not exist", emptySet<String>(), declared - onDisk)
        assertEquals("fixture files that no manifest entry covers", emptySet<String>(), onDisk - declared)
    }

    @Test
    fun `manifest entries are well formed`() {
        val kinds = manifest.getJSONArray("kinds").let { array ->
            (0 until array.length()).map { array.getString(it) }.toSet()
        }
        val seenTypes = mutableSetOf<String>()

        for (entry in messages) {
            val fixture = entry.getString("fixture")
            assertTrue(
                "$fixture has an unknown direction",
                entry.getString("direction") in setOf("host-to-companion", "companion-to-host"),
            )
            assertTrue(
                "duplicate manifest entry for ${entry.getString("type")}",
                seenTypes.add(entry.getString("type")),
            )

            val required = entry.getJSONObject("required").asKindMap()
            val optional = entry.getJSONObject("optional").asKindMap()
            assertEquals("$fixture must require \"type\"", "string", required["type"])
            assertEquals(
                "$fixture lists a key as both required and optional",
                emptySet<String>(),
                required.keys intersect optional.keys,
            )

            for (kind in required.values + optional.values) {
                assertTrue("$fixture uses unknown kind $kind", kinds.contains(kind))
            }
        }
    }

    @Test
    fun `fixtures conform to the manifest`() {
        for (entry in messages) {
            val fixtureName = entry.getString("fixture")
            val frame = readJson(File(fixturesDir, fixtureName))
            val required = entry.getJSONObject("required").asKindMap()
            val optional = entry.getJSONObject("optional").asKindMap()

            assertEquals(
                "$fixtureName declares the wrong type",
                entry.getString("type"),
                frame.getString("type"),
            )

            for ((field, kind) in required) {
                assertTrue(
                    "$fixtureName is missing required field \"$field\"",
                    frame.has(field),
                )
                checkKind(fixtureName, field, frame.get(field), kind)
            }

            for ((field, kind) in optional) {
                if (!frame.has(field)) continue
                checkKind(fixtureName, field, frame.get(field), kind)
            }

            val undocumented = frame.keys().asSequence().toSet() - required.keys - optional.keys
            assertEquals(
                "$fixtureName carries undocumented fields: $undocumented",
                emptySet<String>(),
                undocumented,
            )

            if (frame.has("version")) {
                assertEquals(
                    "$fixtureName declares a different protocol version",
                    manifestVersion,
                    frame.getInt("version"),
                )
            }
        }
    }

    @Test
    fun `companion builds exactly the documented hello frame`() {
        val fixture = readJson(File(fixturesDir, "companion.hello.json"))
        val built = Protocol.hello(
            device = fixture.getString("device"),
            android = fixture.getInt("android"),
        )
        assertTrue(
            "built hello differs from fixture\nfixture: $fixture\nbuilt:   $built",
            jsonEqual(fixture, built),
        )
        assertEquals(Protocol.VERSION, built.getInt("version"))
    }

    @Test
    fun `hello frame omits a blank token`() {
        val withoutToken = Protocol.hello("Pixel", 34, token = "   ")
        assertTrue("blank token should not be advertised", !withoutToken.has("token"))

        val withToken = Protocol.hello("Pixel", 34, token = "abc123")
        assertEquals("abc123", withToken.getString("token"))
    }

    @Test
    fun `capability list is the documented one`() {
        val fixture = readJson(File(fixturesDir, "companion.hello.json"))
        val documented = fixture.getJSONArray("capabilities").let { array ->
            (0 until array.length()).map { array.getString(it) }
        }
        assertEquals(documented, Protocol.CAPABILITIES)
        assertNotNull(Protocol.CAPABILITIES.firstOrNull())
    }

    @Test
    fun `ping and pong are a matched pair`() {
        val ping = readJson(File(fixturesDir, "device.ping.json"))
        val pong = readJson(File(fixturesDir, "device.pong.json"))
        assertEquals(ping.getString("nonce"), pong.getString("nonce"))
    }
}
