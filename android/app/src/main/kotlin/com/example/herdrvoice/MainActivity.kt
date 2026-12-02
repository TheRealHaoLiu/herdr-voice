// The app's screen: the threads on the left, the open thread's conversation on the right, and the talk button.
// Plain views, laid out in code. On a device with a controller the right shoulder button is the talk button
// (hold it, talk, let go) and the left one silences the reading.
//
// "Machine…" names the one machine the app talks to: it asks the machine for its host key, shows the key's
// fingerprint to compare, and connects only once the person trusts it. The key to add to that machine's
// authorized_keys is shown there and written to ssh-key.pub in the app's folder. A computer can set the machine too:
//   adb shell am start -n com.example.herdrvoice/.MainActivity --es host H --ei port 22 --es user U --es hostkey "ssh-ed25519 AAAA…"
package com.example.herdrvoice

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import herdrvoice.core.Who
import herdrvoice.ssh.HostKeyInfo
import herdrvoice.ssh.SshEndpoint
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class MainActivity : Activity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private lateinit var model: Model
    private lateinit var status: TextView
    private lateinit var list: LinearLayout
    private lateinit var talk: Button
    private lateinit var allow: Button
    private lateinit var deny: Button
    private lateinit var title: TextView
    private lateinit var conversation: TextView
    private lateinit var conversationScroll: ScrollView
    private lateinit var notice: TextView
    private var shown: Ui? = null
    private var talkKeyDown = false

    private fun dp(n: Int) = (n * resources.displayMetrics.density).toInt()

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        status = TextView(this).apply { textSize = 13f; setPadding(dp(12), dp(8), dp(12), dp(4)) }
        notice = TextView(this).apply { textSize = 14f; setTextColor(Color.rgb(255, 200, 90)); setPadding(dp(12), dp(4), dp(12), dp(4)); visibility = View.GONE }
        list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        title = TextView(this).apply { textSize = 16f; typeface = Typeface.DEFAULT_BOLD; setPadding(dp(12), dp(6), dp(12), dp(6)) }
        conversation = TextView(this).apply { textSize = 15f; setPadding(dp(12), dp(4), dp(12), dp(12)); setTextIsSelectable(false) }
        conversationScroll = ScrollView(this).apply { addView(conversation) }
        talk = Button(this).apply { text = "Hold to talk"; textSize = 18f; isAllCaps = false }
        allow = Button(this).apply { text = "Allow"; isAllCaps = false; visibility = View.GONE }
        deny = Button(this).apply { text = "Deny"; isAllCaps = false; visibility = View.GONE }
        val hush = Button(this).apply { text = "Silence"; isAllCaps = false }

        val right = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            addView(title)
            addView(conversationScroll, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
            addView(LinearLayout(this@MainActivity).apply {
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(8), dp(4), dp(8), dp(8))
                addView(talk, LinearLayout.LayoutParams(0, dp(64), 1f))
                addView(hush, LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)))
                addView(allow, LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)))
                addView(deny, LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)))
            })
        }
        val body = LinearLayout(this).apply {
            addView(ScrollView(this@MainActivity).apply { addView(list) }, LinearLayout.LayoutParams(0, MATCH_PARENT, 1f))
            addView(right, LinearLayout.LayoutParams(0, MATCH_PARENT, 2f))
        }
        val machine = Button(this).apply { text = "Machine…"; isAllCaps = false; setOnClickListener { askMachine() } }
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            fitsSystemWindows = true
            addView(LinearLayout(this@MainActivity).apply {
                gravity = Gravity.CENTER_VERTICAL
                addView(status, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
                addView(machine, LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT))
            })
            addView(notice)
            addView(body, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        })

        talk.setOnTouchListener { v, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { v.isPressed = true; model.talkDown() }
                MotionEvent.ACTION_UP -> { v.isPressed = false; model.talkUp() }
                MotionEvent.ACTION_CANCEL -> { v.isPressed = false; model.talkCancel() }
            }
            true
        }
        hush.setOnClickListener { model.hush() }
        allow.setOnClickListener { model.answer(true) }
        deny.setOnClickListener { model.answer(false) }

        val needed = listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS).filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (needed.isNotEmpty()) requestPermissions(needed.toTypedArray(), 1)
        // With the microphone already allowed the service can say so when it starts; otherwise it starts once the person answers.
        if (Manifest.permission.RECORD_AUDIO !in needed) VoiceService.start(this)
        model = Hub.model(this)
        configure(intent)
        scope.launch { model.ui.collect { show(it) } }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        VoiceService.start(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        configure(intent)
    }

    /** A machine named by the computer that started the app (see the top of this file). */
    private fun configure(i: Intent?) {
        val host = i?.getStringExtra("host") ?: return
        model.setMachine(SavedMachine(host, i.getIntExtra("port", 22), i.getStringExtra("user") ?: "", listOfNotNull(i.getStringExtra("hostkey"))))
        i.getStringExtra("open")?.let { model.open(it) }
    }

    /** The form that names the machine. Nothing is trusted or saved until the person has seen the host key. */
    private fun askMachine() {
        val now = model.savedMachine()
        fun field(hint: String, value: String, number: Boolean = false) = EditText(this).apply {
            this.hint = hint; setText(value); isSingleLine = true
            inputType = if (number) InputType.TYPE_CLASS_NUMBER else InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        }
        val host = field("Address (name or IP)", now?.host ?: "")
        val port = field("Port", (now?.port ?: 22).toString(), number = true)
        val user = field("User name on that machine", now?.user ?: "")
        val key = TextView(this).apply {
            text = "This device signs in with its own key. Add this line to ~/.ssh/authorized_keys on the machine:\n\n${shown?.keyLine ?: ""}"
            textSize = 12f; setTextIsSelectable(true); setPadding(0, dp(12), 0, 0)
        }
        val form = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(8), dp(20), 0)
            addView(host); addView(port); addView(user); addView(key)
        }
        AlertDialog.Builder(this).setTitle("The machine your agents run on").setView(ScrollView(this).apply { addView(form) })
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Look up its key") { _, _ ->
                val h = host.text.toString().trim()
                val u = user.text.toString().trim()
                val p = port.text.toString().toIntOrNull() ?: 22
                if (h.isEmpty() || u.isEmpty()) { toast("An address and a user name are both needed."); return@setPositiveButton }
                toast("Asking $h for its key…")
                scope.launch {
                    try {
                        val seen = model.lookAt(SshEndpoint(h, p, u))
                        confirmMachine(h, p, u, seen)
                    } catch (e: Exception) {
                        toast("Could not reach $h: ${e.message ?: "no answer"}")
                    }
                }
            }.show()
    }

    private fun confirmMachine(host: String, port: Int, user: String, seen: HostKeyInfo) {
        val known = model.savedMachine()?.takeIf { it.host == host && it.port == port }?.hostKeys ?: emptyList()
        val words = (if (seen.line in known) "This is the key the app already trusts for $host.\n\n" else "") +
            "$host shows this key:\n\n${seen.fingerprint}\n(${seen.algorithm})\n\n" +
            "Compare it with what the machine itself prints for\nssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub\n\nTrust it only if they are the same."
        AlertDialog.Builder(this).setTitle("Is this your machine?").setMessage(words)
            .setNegativeButton("Do not trust", null)
            .setPositiveButton("Trust and connect") { _, _ -> model.setMachine(SavedMachine(host, port, user, listOf(seen.line))) }
            .show()
    }

    private fun toast(text: String) = Toast.makeText(this, text, Toast.LENGTH_LONG).show()

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun show(ui: Ui) {
        val before = shown
        shown = ui
        status.text = listOf(ui.status, ui.speech).filter { it.isNotEmpty() }.joinToString("  ·  ") +
            if (ui.rows.isEmpty() && !ui.online && ui.keyLine.isNotEmpty()) "\nThis device's key: ${ui.keyLine}" else ""
        val banner = ui.banner?.let { "${it.name}: ${it.text}" }
        val words = listOfNotNull(ui.notice, banner).joinToString("\n")
        notice.text = words
        notice.visibility = if (words.isEmpty()) View.GONE else View.VISIBLE

        if (before?.rows != ui.rows || before.open != ui.open) {
            val focused = (currentFocus?.tag as? String)
            list.removeAllViews()
            if (ui.rows.isEmpty()) list.addView(TextView(this).apply { text = if (ui.online) "No agents are running on this machine." else ""; setPadding(dp(12), dp(12), dp(12), dp(12)) })
            for (r in ui.rows) {
                list.addView(Button(this).apply {
                    tag = r.id
                    isAllCaps = false
                    gravity = Gravity.START or Gravity.CENTER_VERTICAL
                    val mark = when { r.permission != null -> "Asks: ${r.permission.what}"; r.unheard > 0 -> "${r.unheard} unheard"; else -> r.state }
                    text = "${if (r.id == ui.open) "▶ " else ""}${r.name}\n$mark"
                    if (r.id == ui.open) setTypeface(typeface, Typeface.BOLD)
                    setOnClickListener { model.open(r.id) }
                    if (r.id == focused) post { requestFocus() }
                }, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            }
        }

        val row = ui.rows.firstOrNull { it.id == ui.open }
        title.text = row?.let { "${it.name}  ·  ${it.state}" } ?: "Choose a thread"
        val request = row?.permission
        allow.visibility = if (request != null) View.VISIBLE else View.GONE
        deny.visibility = allow.visibility
        if (before?.lines != ui.lines || before.reading != ui.reading || before.open != ui.open) {
            conversation.text = buildString {
                for (l in ui.lines) {
                    val who = when (l.who) { Who.Me -> "You"; Who.Announce -> "Announcement"; Who.Agent -> row?.name ?: "Agent" }
                    val reading = ui.reading == (ui.open to l.seq)
                    append(if (reading) "🔊 " else "").append(who).append(": ").append(l.words).append("\n\n")
                }
                if (request != null) append("Asks to be allowed: ").append(request.what).append("\n")
            }
            conversationScroll.post { conversationScroll.fullScroll(View.FOCUS_DOWN) }
        }
        talk.text = when (ui.phase) {
            Phase.Idle -> if (row == null) "Choose a thread to talk to" else "Hold to talk"
            Phase.Recording -> "Listening… let go to send"
            Phase.Transcribing -> "Working out what you said…"
            Phase.Sending -> "Sending…"
        }
    }

    // The controller: the right shoulder button is the talk button, the left one silences the reading.
    override fun dispatchKeyEvent(e: KeyEvent): Boolean {
        when (e.keyCode) {
            KeyEvent.KEYCODE_BUTTON_R1 -> {
                if (e.action == KeyEvent.ACTION_DOWN && !talkKeyDown) { talkKeyDown = true; model.talkDown() }
                if (e.action == KeyEvent.ACTION_UP && talkKeyDown) { talkKeyDown = false; model.talkUp() }
                return true
            }
            KeyEvent.KEYCODE_BUTTON_L1 -> {
                if (e.action == KeyEvent.ACTION_UP) model.hush()
                return true
            }
        }
        return super.dispatchKeyEvent(e)
    }
}
