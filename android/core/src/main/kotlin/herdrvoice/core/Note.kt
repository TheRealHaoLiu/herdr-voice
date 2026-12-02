// The shared note "herdr-voice" that herdr-core keeps on each host: what has been heard, which device is
// pinned, and which devices exist. Follows ios/Core/Sources/HerdrVoiceCore/Note.swift and server/rules.ts,
// with the same keys, so every client sees the same state. A note is never changed in place: each edit
// gives a new one, and fields this code does not know are kept.
package herdrvoice.core

import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

data class Pin(val device: String?, val at: Long)
data class Marks(val heard: Long?, val from: String?, val fromAt: Long?)
data class DeviceInfo(val name: String, val seen: Long)

object Note {
    const val NAME = "herdr-voice"
    const val VERSION = 1L

    private fun obj(v: JsonElement?): JsonObject? = v as? JsonObject

    private fun int(v: JsonElement?): Long? {
        val p = v as? JsonPrimitive ?: return null
        if (p.isString || p is JsonNull) return null
        p.content.toLongOrNull()?.let { return it }
        val d = p.content.toDoubleOrNull() ?: return null
        return if (d.isFinite() && d == Math.floor(d)) d.toLong() else null
    }

    private fun str(v: JsonElement?): String? = (v as? JsonPrimitive)?.takeIf { it.isString }?.content

    private fun text(s: String?): JsonElement = if (s == null) JsonNull else JsonPrimitive(s)

    /** A note of this version as it is (unknown fields kept), or a fresh one. */
    fun from(value: JsonElement?): JsonObject {
        val o = obj(value)
        return if (o != null && int(o["v"]) == VERSION) o else JsonObject(mapOf("v" to JsonPrimitive(VERSION)))
    }

    fun pin(n: JsonObject): Pin? {
        val p = obj(n["pin"]) ?: return null
        val at = int(p["at"]) ?: return null
        return Pin(str(p["device"]), at)
    }

    fun setPin(n: JsonObject, pin: Pin?): JsonObject =
        if (pin == null) JsonObject(n - "pin")
        else JsonObject(n + ("pin" to JsonObject(mapOf("device" to text(pin.device), "at" to JsonPrimitive(pin.at)))))

    fun devices(n: JsonObject): Map<String, DeviceInfo> =
        (obj(n["devices"]) ?: emptyMap()).mapValues { (_, v) ->
            val o = obj(v)
            DeviceInfo(str(o?.get("name")) ?: "", int(o?.get("seen")) ?: 0)
        }

    fun touchDevice(n: JsonObject, id: String, name: String, now: Long): JsonObject {
        val d = obj(n["devices"]) ?: emptyMap()
        val e = obj(d[id]) ?: emptyMap()
        val entry = JsonObject(e + ("name" to JsonPrimitive(name)) + ("seen" to JsonPrimitive(now)))
        return JsonObject(n + ("devices" to JsonObject(d + (id to entry))))
    }

    fun marks(n: JsonObject, terminal: String): Marks? {
        val t = obj(obj(n["threads"])?.get(terminal)) ?: return null
        return Marks(int(t["heard"]), str(t["from"]), int(t["fromAt"]))
    }

    private fun editThread(n: JsonObject, terminal: String, body: (Map<String, JsonElement>) -> Map<String, JsonElement>): JsonObject {
        val all = obj(n["threads"]) ?: emptyMap()
        val t = obj(all[terminal]) ?: emptyMap()
        return JsonObject(n + ("threads" to JsonObject(all + (terminal to JsonObject(body(t))))))
    }

    /** Marks lines up to `seq` heard; never moves backwards. */
    fun markHeard(n: JsonObject, terminal: String, seq: Long): JsonObject =
        editThread(n, terminal) { t -> if (seq > (int(t["heard"]) ?: 0)) t + ("heard" to JsonPrimitive(seq)) else t }

    fun markFrom(n: JsonObject, terminal: String, device: String, at: Long): JsonObject =
        editThread(n, terminal) { t -> t + ("from" to JsonPrimitive(device)) + ("fromAt" to JsonPrimitive(at)) }

    fun removeThread(n: JsonObject, terminal: String): JsonObject =
        JsonObject(n + ("threads" to JsonObject((obj(n["threads"]) ?: emptyMap()) - terminal)))
}
