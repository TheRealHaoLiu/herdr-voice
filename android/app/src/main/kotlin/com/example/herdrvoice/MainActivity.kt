// The app's screen: the threads on the left, the open thread's conversation on the right, and the talk button.
// On a device with two screens "Both screens" opens a second copy of this screen on the other display: the
// device's first (upper) screen then shows the conversation, and the other the threads and the buttons.
// Plain views, laid out in code. On a device with a controller the right shoulder button is the talk button
// (hold it, talk, let go) and the left one silences the reading.
//
// "Settings" holds mute, announcements, the pin, the choice of voice and the machine. The machine's form names
// the one machine the app talks to: it asks the machine for its host key, shows the key's
// fingerprint to compare, and connects only once the person trusts it. The key to add to that machine's
// authorized_keys is shown there and written to ssh-key.pub in the app's folder. A computer can set the machine too:
//   adb shell am start -n com.example.herdrvoice/.MainActivity --es host H --ei port 22 --es user U --es hostkey "ssh-ed25519 AAAA…"
package com.example.herdrvoice

import android.Manifest
import android.app.Activity
import android.app.ActivityOptions
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.text.InputType
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.graphics.drawable.GradientDrawable
import android.text.TextPaint
import android.text.method.LinkMovementMethod
import android.text.style.ClickableSpan
import android.text.style.ForegroundColorSpan
import android.widget.HorizontalScrollView
import android.widget.FrameLayout
import android.view.Display
import android.view.Gravity
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import herdrvoice.core.Who
import herdrvoice.ssh.HostKeyInfo
import herdrvoice.ssh.SshEndpoint
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.launch

@OptIn(ExperimentalCoroutinesApi::class)
class MainActivity : Activity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    /** The model in use: another one after the mode changes. */
    private val model: AppModel get() = Hub.model(this)
    /** The same, when the app is in the mode that has it. */
    private val standalone: Model? get() = model as? Model
    private val client: ClientModel? get() = model as? ClientModel
    private lateinit var status: TextView
    private lateinit var list: LinearLayout
    private lateinit var talk: Button
    private lateinit var allow: Button
    private lateinit var deny: Button
    private lateinit var title: TextView
    private lateinit var conversation: TextView
    private lateinit var conversationScroll: ScrollView
    private lateinit var listScroll: ScrollView
    private lateinit var live: TextView
    private lateinit var hush: Button
    private lateinit var look: Button
    private lateinit var takeNow: Button
    /** Stops the open thread's agent; there only while it is working. */
    private lateinit var halt: Button
    private lateinit var machine: Button
    private lateinit var screens: Button
    /** This screen was opened by the other one, for the app to be on both. */
    private var companion = false
    private var arranged: Part? = null
    private lateinit var notice: TextView
    private var shown: Ui? = null
    /** The controller's talk trigger is held, as a key and as an axis: a controller may report it either way or both. */
    private var triggerKey = false
    private var triggerAxis = false
    /** The other trigger was past half way at the last look, so that only its pull counts as a press. */
    private var otherTrigger = false
    /** What is being recorded was cancelled while the trigger or the finger is still down: letting go sends nothing. */
    private var cancelled = false
    /** The finger has slid off the talk button: letting go now cancels, sliding back keeps what was said. */
    private var armed = false
    /** The colour of a button's words as the device gives it. */
    private var plainText = 0

    private fun dp(n: Int) = (n * resources.displayMetrics.density).toInt()

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        companion = intent?.getBooleanExtra("companion", false) == true
        status = TextView(this).apply { textSize = 13f; setPadding(dp(12), dp(8), dp(12), dp(4)) }
        notice = TextView(this).apply { textSize = 14f; setTextColor(Color.rgb(255, 200, 90)); setPadding(dp(12), dp(4), dp(12), dp(4)); visibility = View.GONE }
        list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        listScroll = ScrollView(this).apply { addView(list) }
        title = TextView(this).apply { textSize = 16f; typeface = Typeface.DEFAULT_BOLD; setPadding(dp(12), dp(6), dp(12), dp(6)) }
        conversation = TextView(this).apply {
            textSize = 15f; setPadding(dp(12), dp(4), dp(12), dp(12)); setTextIsSelectable(false)
            // A line is tapped to hear it again, and the one being read to stop it.
            movementMethod = LinkMovementMethod.getInstance()
            highlightColor = Color.argb(40, 255, 255, 255)
        }
        conversationScroll = ScrollView(this).apply { addView(conversation) }
        live = TextView(this).apply { textSize = 16f; setTypeface(typeface, Typeface.ITALIC); setTextColor(Color.rgb(150, 210, 255)); setPadding(dp(12), dp(6), dp(12), dp(6)); visibility = View.GONE }
        talk = Button(this).apply { text = "Hold to talk"; textSize = 18f; isAllCaps = false }
        allow = Button(this).apply { text = "Allow"; isAllCaps = false; visibility = View.GONE }
        deny = Button(this).apply { text = "Deny"; isAllCaps = false; visibility = View.GONE }
        hush = Button(this).apply { text = "Mute"; isAllCaps = false }
        look = Button(this).apply { text = "Screen"; isAllCaps = false; setOnClickListener { agentScreen() } }
        halt = Button(this).apply { text = "Stop"; isAllCaps = false; visibility = View.GONE; setTextColor(Color.rgb(255, 150, 130)); setOnClickListener { model.stopAgent() } }
        takeNow = Button(this).apply { text = "Send now"; isAllCaps = false; visibility = View.GONE; setOnClickListener { model.sendNow() } }
        machine = Button(this).apply { text = "Settings"; isAllCaps = false; setOnClickListener { settings() } }
        screens = Button(this).apply { isAllCaps = false; setOnClickListener { toggleScreens() } }

        plainText = talk.currentTextColor
        // Hold to talk, let go to send, as on the phone: a finger that slides off the button only arms the cancel
        // (the button says so), sliding back keeps what was said, and letting go while off sends nothing.
        talk.setOnTouchListener { v, e ->
            fun arm(on: Boolean) {
                if (armed == on) return
                armed = on
                v.isPressed = !on
                talk.setTextColor(if (on) Color.rgb(255, 150, 130) else plainText)
                shown?.let { talkWords(it) }
            }
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { cancelled = false; armed = false; v.isPressed = true; model.talkDown() }
                MotionEvent.ACTION_MOVE -> {
                    val slack = dp(12).toFloat()
                    arm(e.x < -slack || e.y < -slack || e.x > v.width + slack || e.y > v.height + slack)
                }
                MotionEvent.ACTION_UP -> {
                    val drop = armed
                    arm(false); v.isPressed = false
                    if (drop) cancelTalk() else if (!cancelled) model.talkUp()
                    cancelled = false
                }
                MotionEvent.ACTION_CANCEL -> { arm(false); v.isPressed = false; if (!cancelled) model.talkCancel(); cancelled = false }
            }
            true
        }
        // A switch whose state shows: muted, nothing is read and the button says so until it is pressed again.
        hush.setOnClickListener { model.setMuted(shown?.settings?.muted != true) }
        allow.setOnClickListener { model.answer(true) }
        deny.setOnClickListener { model.answer(false) }

        val needed = listOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS).filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (needed.isNotEmpty()) requestPermissions(needed.toTypedArray(), 1)
        // With the microphone already allowed the service can say so when it starts; otherwise it starts once the person answers.
        if (Manifest.permission.RECORD_AUDIO !in needed) VoiceService.start(this)
        configure(intent)
        arrange()
        scope.launch { Hub.models.filterNotNull().flatMapLatest { it.ui }.collect { show(it) } }
        scope.launch {
            combine(Hub.both, Hub.showing) { both, showing -> both to showing }.collect { (both, _) ->
                // The second screen was only there for the first: it goes when both screens are no longer asked for.
                if (companion && !both) finish() else arrange()
            }
        }
    }

    // One screen or two

    private enum class Part { Everything, Threads, Conversation }

    private val myDisplay: Int get() = display?.displayId ?: Display.DEFAULT_DISPLAY
    private fun otherDisplay(): Display? = getSystemService(DisplayManager::class.java).displays.firstOrNull { it.displayId != myDisplay }

    /**
     * What this screen shows. With the app on both screens, the device's first screen (the upper one) shows the
     * conversation and the other shows the threads and the buttons; otherwise one screen shows everything.
     */
    private fun part(): Part = when {
        !Hub.both.value || Hub.showing.value.size < 2 -> Part.Everything
        myDisplay == Display.DEFAULT_DISPLAY -> Part.Conversation
        else -> Part.Threads
    }

    /** Lays the views out for this screen's part. The views themselves are made once and keep what they show. */
    private fun arrange() {
        val now = part()
        if (now == arranged) return
        arranged = now
        for (v in listOf(status, notice, listScroll, title, conversationScroll, live, talk, hush, look, takeNow, halt, allow, deny, machine, screens)) (v.parent as? ViewGroup)?.removeView(v)
        screens.text = if (Hub.both.value) "One screen" else "Both screens"
        screens.visibility = if (otherDisplay() != null) View.VISIBLE else View.GONE
        val big = now == Part.Conversation
        title.textSize = if (big) 20f else 16f
        conversation.textSize = if (big) 19f else 15f
        live.textSize = if (big) 20f else 16f
        fun row(vararg views: Pair<View, LinearLayout.LayoutParams>) = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            for ((v, p) in views) addView(v, p)
        }
        val header = row(status to LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f), screens to LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT), hush to LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT), machine to LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT))
        val buttons = row(
            talk to LinearLayout.LayoutParams(0, dp(64), 1f), takeNow to LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)), look to LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)),
            halt to LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)), allow to LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)), deny to LinearLayout.LayoutParams(WRAP_CONTENT, dp(64)),
        ).apply { setPadding(dp(8), dp(4), dp(8), dp(8)) }
        fun column(build: LinearLayout.() -> Unit) = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; build() }
        val fill = { LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f) }
        setContentView(column {
            fitsSystemWindows = true
            when (now) {
                Part.Everything -> {
                    addView(header); addView(notice)
                    addView(LinearLayout(this@MainActivity).apply {
                        addView(listScroll, LinearLayout.LayoutParams(0, MATCH_PARENT, 1f))
                        addView(column { addView(conversationScroll, fill()); addView(live); addView(buttons) }, LinearLayout.LayoutParams(0, MATCH_PARENT, 2f))
                    }, fill())
                }
                Part.Threads -> { addView(header); addView(notice); addView(listScroll, fill()); addView(live); addView(buttons) }
                Part.Conversation -> { addView(notice); addView(conversationScroll, fill()); addView(live) }
            }
        })
        conversationScroll.post { conversationScroll.fullScroll(View.FOCUS_DOWN) }
    }

    /** "Both screens" opens the app's second screen on the other display; "One screen" closes it. */
    private fun toggleScreens() {
        if (Hub.both.value) { Hub.both.value = false; return }
        val other = otherDisplay() ?: return
        Hub.both.value = true
        try {
            startActivity(
                Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_MULTIPLE_TASK).putExtra("companion", true),
                ActivityOptions.makeBasic().setLaunchDisplayId(other.displayId).toBundle(),
            )
        } catch (e: Exception) {
            Hub.both.value = false
            toast("The other screen could not be used: ${e.message ?: "refused"}")
        }
    }

    override fun onStart() {
        super.onStart()
        Hub.showing.value = Hub.showing.value + myDisplay
    }

    override fun onStop() {
        Hub.showing.value = Hub.showing.value - myDisplay
        super.onStop()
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
        i?.getStringExtra("mode")?.let { if (it == Mode.CLIENT || it == Mode.STANDALONE) Hub.setMode(this, it) }
        // A pairing link from the computer the server runs on: the app goes into the client mode and pairs.
        i?.getStringExtra("pair")?.let { link ->
            Hub.setMode(this, Mode.CLIENT)
            scope.launch { toast(client?.pair(link) { runOnUiThread { toast("Waiting for approval on the Mac…") } } ?: "Paired with the server.") }
        }
        val host = i?.getStringExtra("host")
        if (host != null) {
            Hub.setMode(this, Mode.STANDALONE)
            standalone?.setMachine(SavedMachine(host, i.getIntExtra("port", 22), i.getStringExtra("user") ?: "", listOfNotNull(i.getStringExtra("hostkey"))))
        }
        i?.getStringExtra("open")?.let { model.open(it) }
    }

    /** The settings: what is read aloud and in which voice, and the machine. Each choice takes effect at once. */
    private fun settings() {
        val ui = shown ?: return
        fun check(label: String, on: Boolean, change: (Boolean) -> Unit) = CheckBox(this).apply {
            text = label; isChecked = on; textSize = 16f; setPadding(dp(4), dp(10), dp(4), dp(10))
            setOnCheckedChangeListener { _, now -> change(now) }
        }
        fun heading(label: String) = TextView(this).apply { text = label; textSize = 13f; setTypeface(typeface, Typeface.BOLD); setPadding(dp(4), dp(18), dp(4), dp(4)) }
        val clientMode = ui.mode == Mode.CLIENT
        fun choices(options: List<Pair<String, String>>, chosen: String) = RadioGroup(this).apply {
            for ((i, option) in options.withIndex()) {
                addView(RadioButton(this@MainActivity).apply { id = i + 1; text = option.second; textSize = 16f; tag = option.first })
                if (option.first == chosen) check(i + 1)
            }
        }
        val own = listOf(Voice.SUPERTONIC to "Supertonic, made on this device", Voice.GOOGLE to "Google's voice (quicker to start)")
        val voices = choices(if (clientMode) listOf(Voice.SERVER to "The server's voice") + own else own, if (clientMode) ui.settings.clientVoice else ui.settings.voice)
        voices.setOnCheckedChangeListener { group, id -> (group.findViewById<RadioButton>(id)?.tag as? String)?.let { model.setVoice(it) } }
        val modes = choices(listOf(Mode.STANDALONE to "By itself: SSH to the machine, speech on this device", Mode.CLIENT to "Through a herdr-voice server, like its web page"), ui.mode)
        val form = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(4), dp(20), dp(4))
            addView(heading("Reading aloud"))
            addView(check("Mute: nothing is read, replies wait as unheard", ui.settings.muted) { model.setMuted(it) })
            addView(check("Read announcements from other threads", ui.settings.announcements) { model.setAnnouncements(it) })
            addView(check("Keep the reading on this device, whichever device I talk from", ui.pinnedHere) { model.setPinned(it) })
            addView(heading("Voice"))
            addView(voices)
            addView(Button(this@MainActivity).apply {
                isAllCaps = false
                text = "Supertonic's speaker: ${Hub.voice(this@MainActivity).speaker + 1}…"
                setOnClickListener { chooseSpeaker { text = "Supertonic's speaker: ${Hub.voice(this@MainActivity).speaker + 1}…" } }
            })
            addView(Button(this@MainActivity).apply {
                isAllCaps = false
                text = "Google's voice…"
                setOnClickListener { chooseSystemVoice() }
            })
            addView(heading("How the app reaches your agents"))
            addView(modes)
            addView(heading(if (clientMode) "Server" else "Machine"))
            addView(TextView(this@MainActivity).apply { text = ui.status; textSize = 14f; setPadding(dp(4), dp(4), dp(4), dp(4)) })
        }
        val dialog = AlertDialog.Builder(this).setTitle("Settings").setView(ScrollView(this).apply { addView(form) })
            .setPositiveButton("Done", null).create()
        form.addView(Button(this).apply {
            isAllCaps = false
            text = if (clientMode) "Pair with a server…" else "Change the machine…"
            setOnClickListener { dialog.dismiss(); if (clientMode) askPairing() else askMachine() }
        })
        // The other mode has other choices: the menu is shown again for it.
        modes.setOnCheckedChangeListener { group, id ->
            (group.findViewById<RadioButton>(id)?.tag as? String)?.let { Hub.setMode(this, it) }
            dialog.dismiss()
            form.postDelayed({ if (!isFinishing) settings() }, 300)
        }
        dialog.show()
    }

    /**
     * What the open thread's agent has on its screen, as text, in a window over this one. It is read again every
     * few seconds while the window is open. A terminal's lines are long: the text can be moved sideways.
     */
    private fun agentScreen() {
        val ui = shown ?: return
        val row = ui.rows.firstOrNull { it.id == ui.open } ?: return toast("Choose a thread first.")
        val text = TextView(this).apply { typeface = Typeface.MONOSPACE; textSize = 11f; setPadding(dp(12), dp(8), dp(12), dp(8)); setTextIsSelectable(true); text = "Reading the screen…" }
        val down = ScrollView(this).apply { addView(HorizontalScrollView(this@MainActivity).apply { addView(text) }) }
        val dialog = AlertDialog.Builder(this).setTitle(row.name).setView(down).setPositiveButton("Close", null).create()
        val reading = scope.launch {
            var first = true
            while (true) {
                val now = try { model.screen().ifEmpty { "Nothing is on its screen." } } catch (e: IllegalStateException) { e.message ?: "The screen could not be read." }
                // The newest lines are at the end: they are shown first, and after that the text stays where the person moved it.
                val atEnd = first || down.scrollY + down.height >= text.height - dp(24)
                if (text.text.toString() != now) { text.text = now; if (atEnd) down.post { down.fullScroll(View.FOCUS_DOWN) } }
                first = false
                delay(3_000)
            }
        }
        dialog.setOnDismissListener { reading.cancel() }
        dialog.show()
    }

    /** Reads a few words in a voice, off the main thread; says so when that voice is not there. */
    private fun hear(which: String) {
        val voice = Hub.voice(this)
        scope.launch {
            val there = withContext(Dispatchers.IO) { voice.sample(which) }
            if (!there) toast(if (which == Voice.GOOGLE) "Google's voice is not on this device." else "The voice is not loaded yet.")
        }
    }

    /** Supertonic's speakers, all in the one model: choosing one reads a few words in it. */
    private fun chooseSpeaker(done: () -> Unit) {
        val voice = Hub.voice(this)
        val names = Array(voice.speakers) { "Speaker ${it + 1}" }
        AlertDialog.Builder(this).setTitle("Supertonic's speaker")
            .setSingleChoiceItems(names, voice.speaker.coerceIn(0, names.size - 1)) { _, which -> voice.speaker = which; hear(Voice.SUPERTONIC) }
            .setPositiveButton("Done", null)
            .setOnDismissListener { voice.stop(); done() }
            .show()
    }

    /** The English voices of Google's engine on this device: choosing one reads a few words in it. */
    private fun chooseSystemVoice() {
        val voice = Hub.voice(this)
        scope.launch {
            val found = withContext(Dispatchers.IO) { voice.systemVoices() }
            if (isFinishing) return@launch
            if (found.isEmpty()) return@launch toast("Google's voice is not on this device.")
            val names = arrayOf("The engine's own choice") + found.map { it.shown }
            val at = found.indexOfFirst { it.name == voice.systemVoice } + 1
            AlertDialog.Builder(this@MainActivity).setTitle("Google's voice")
                .setSingleChoiceItems(names, at) { _, which -> voice.systemVoice = if (which == 0) null else found[which - 1].name; hear(Voice.GOOGLE) }
                .setPositiveButton("Done", null)
                .setOnDismissListener { voice.stop() }
                .show()
        }
    }

    /** Pairing with a herdr-voice server: the link its machine hands out, which holds a code that works once, for two minutes. */
    private fun askPairing() {
        val link = EditText(this).apply {
            hint = "https://<address>:<port>/#pair=<code>"; isSingleLine = true
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        }
        val words = TextView(this).apply {
            text = "The computer the server runs on hands out a pairing link that works once, for two minutes (server/README.md, \"Pairing\"). " +
                "Type or paste it here, then allow the pairing on that computer." + (client?.pairedServer()?.let { "\n\nPaired now with $it." } ?: "")
            textSize = 13f; setPadding(0, 0, 0, dp(8))
        }
        val form = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(20), dp(8), dp(20), 0); addView(words); addView(link) }
        AlertDialog.Builder(this).setTitle("Pair with a server").setView(form)
            .setNegativeButton("Cancel", null)
            .setPositiveButton("Pair") { _, _ ->
                val text = link.text.toString().trim()
                val c = client
                if (text.isEmpty() || c == null) return@setPositiveButton
                toast("Pairing…")
                scope.launch { toast(c.pair(text) { runOnUiThread { toast("Waiting for approval on the Mac…") } } ?: "Paired with the server.") }
            }.show()
    }

    /** The form that names the machine. Nothing is trusted or saved until the person has seen the host key. */
    private fun askMachine() {
        val machines = standalone ?: return
        val now = machines.savedMachine()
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
                        val seen = machines.lookAt(SshEndpoint(h, p, u))
                        confirmMachine(h, p, u, seen)
                    } catch (e: Exception) {
                        toast("Could not reach $h: ${e.message ?: "no answer"}")
                    }
                }
            }.show()
    }

    private fun confirmMachine(host: String, port: Int, user: String, seen: HostKeyInfo) {
        val known = standalone?.savedMachine()?.takeIf { it.host == host && it.port == port }?.hostKeys ?: emptyList()
        val words = (if (seen.line in known) "This is the key the app already trusts for $host.\n\n" else "") +
            "$host shows this key:\n\n${seen.fingerprint}\n(${seen.algorithm})\n\n" +
            "Compare it with what the machine itself prints for\nssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub\n\nTrust it only if they are the same."
        AlertDialog.Builder(this).setTitle("Is this your machine?").setMessage(words)
            .setNegativeButton("Do not trust", null)
            .setPositiveButton("Trust and connect") { _, _ -> standalone?.setMachine(SavedMachine(host, port, user, listOf(seen.line))) }
            .show()
    }

    private fun toast(text: String) = Toast.makeText(this, text, Toast.LENGTH_LONG).show()

    override fun onDestroy() {
        // Either screen closed for good (not merely covered): the app is on one screen again.
        if (isFinishing && Hub.both.value) Hub.both.value = false
        scope.cancel()
        super.onDestroy()
    }

    private fun show(ui: Ui) {
        val before = shown
        shown = ui
        // The open thread is the marked one in the list; where its replies are read stands here, in the top line.
        status.text = listOf(ui.status, ui.speech, ui.where).filter { it.isNotEmpty() }.joinToString("  ·  ") +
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
                val button = Button(this).apply {
                    tag = r.id
                    isAllCaps = false
                    gravity = Gravity.START or Gravity.CENTER_VERTICAL
                    val mark = if (r.permission != null) "Asks: ${r.permission.what}" else r.state
                    // A working agent and one that waits for the person stand out in the list.
                    val colour = when {
                        r.permission != null || r.state == "blocked" -> Color.rgb(255, 150, 130)
                        r.state == "working" -> Color.rgb(255, 200, 90)
                        r.state == "done" -> Color.rgb(140, 220, 150)
                        else -> Color.rgb(165, 165, 175)
                    }
                    text = SpannableStringBuilder("${if (r.id == ui.open) "▶ " else ""}${r.name}\n").apply {
                        val from = length
                        append(if (r.state == "working" && r.permission == null) "● $mark" else mark)
                        setSpan(ForegroundColorSpan(colour), from, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    }
                    if (r.id == ui.open) setTypeface(typeface, Typeface.BOLD)
                    if (r.unheard > 0) setPadding(paddingLeft, paddingTop, dp(64), paddingBottom)
                    setOnClickListener { model.open(r.id) }
                    if (r.id == focused) post { requestFocus() }
                }
                // The thread's button, and over its right end how many of its lines wait unheard.
                list.addView(FrameLayout(this).apply {
                    addView(button, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
                    if (r.unheard > 0) addView(TextView(this@MainActivity).apply {
                        text = if (r.unheard > 99) "99+" else r.unheard.toString()
                        contentDescription = "${r.unheard} unheard"
                        textSize = 14f
                        setTypeface(typeface, Typeface.BOLD)
                        setTextColor(Color.rgb(20, 30, 40))
                        gravity = Gravity.CENTER
                        minWidth = dp(30)
                        setPadding(dp(8), 0, dp(8), 0)
                        background = GradientDrawable().apply { cornerRadius = dp(15).toFloat(); setColor(Color.rgb(150, 210, 255)) }
                        // Above the button, which is raised; a touch on it goes to the button.
                        elevation = dp(12).toFloat()
                        outlineProvider = null
                    }, FrameLayout.LayoutParams(WRAP_CONTENT, dp(30), Gravity.END or Gravity.CENTER_VERTICAL).apply { marginEnd = dp(18) })
                }, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
            }
        }

        val row = ui.rows.firstOrNull { it.id == ui.open }
        title.text = (row?.let { "${it.name}  ·  ${it.state}" } ?: "Choose a thread") + if (ui.where.isNotEmpty()) "\n${ui.where}" else ""
        val request = row?.permission
        allow.visibility = if (request != null) View.VISIBLE else View.GONE
        deny.visibility = allow.visibility
        takeNow.visibility = if (ui.canSendNow) View.VISIBLE else View.GONE
        halt.visibility = if (row?.state == "working") View.VISIBLE else View.GONE
        if (before?.settings?.muted != ui.settings.muted || before == null) {
            hush.text = if (ui.settings.muted) "🔇 Muted" else "Mute"
            hush.setTextColor(if (ui.settings.muted) Color.rgb(255, 200, 90) else plainText)
            hush.setTypeface(null, if (ui.settings.muted) Typeface.BOLD else Typeface.NORMAL)
        }
        if (before?.lines != ui.lines || before.reading != ui.reading || before.open != ui.open) {
            // The newest line is brought into view when there is a new one or another thread; a change of the line
            // being read alone (a line tapped to hear it again) leaves the text where the person had it.
            val follow = before?.open != ui.open || before?.lines?.lastOrNull()?.seq != ui.lines.lastOrNull()?.seq
            val at = conversationScroll.scrollY
            // The session's name is in the title, so the agent's lines carry no name: only the person's own lines
            // are marked, by "You" and a colour.
            conversation.text = SpannableStringBuilder().apply {
                for (l in ui.lines) {
                    val start = length
                    if (ui.reading == (ui.open to l.seq)) append("🔊 ")
                    when (l.who) { Who.Me -> append("You: "); Who.Announce -> append("Announcement: "); Who.Agent -> {} }
                    append(l.words)
                    if (l.who == Who.Me) setSpan(ForegroundColorSpan(Color.rgb(150, 210, 255)), start, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    else setSpan(LineTap(l.seq), start, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    append("\n\n")
                }
                if (request != null) append("Asks to be allowed: ").append(request.what).append("\n")
            }
            conversationScroll.post { if (follow) conversationScroll.fullScroll(View.FOCUS_DOWN) else conversationScroll.scrollTo(0, at) }
        }
        val heard = when {
            ui.live.isNotEmpty() -> ui.live
            ui.phase == Phase.Recording -> "…"
            else -> ""
        }
        live.text = heard
        live.visibility = if (heard.isEmpty()) View.GONE else View.VISIBLE
        talkWords(ui)
    }

    /** The talk button's words: what letting go will do. */
    private fun talkWords(ui: Ui) {
        talk.text = when {
            armed && ui.phase == Phase.Recording -> "Let go to cancel  ·  slide back to keep it"
            ui.phase == Phase.Idle -> if (ui.rows.none { it.id == ui.open }) "Choose a thread to talk to" else "Hold to talk"
            ui.phase == Phase.Recording -> "Listening… let go to send"
            ui.phase == Phase.Transcribing -> "Working out what you said…"
            else -> "Sending…"
        }
    }

    /** A line of the conversation as something to tap: the one being read stops, another is read again. It looks like the text it is. */
    private inner class LineTap(val seq: Long) : ClickableSpan() {
        override fun onClick(widget: View) {
            val ui = shown ?: return
            if (ui.reading == (ui.open to seq)) model.skip() else model.replay(seq)
        }
        override fun updateDrawState(ds: TextPaint) {}
    }

    // The app lost the keys while the trigger was held (another window took them): its letting go will never be
    // seen here, so what was being said is dropped, not sent whenever the keys come back.
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus && (triggerKey || triggerAxis)) {
            if (!cancelled) model.talkCancel()
            triggerKey = false; triggerAxis = false; cancelled = false
        }
    }

    /** What is being recorded is dropped and the person is told; letting go then sends nothing. */
    private fun cancelTalk() {
        cancelled = true
        model.talkCancel()
        Toast.makeText(this, "Cancelled: nothing was sent", Toast.LENGTH_SHORT).show()
    }

    /** The talk trigger went down or up, as a key or as an axis. Talking lasts while either says it is held. */
    private fun trigger(key: Boolean = triggerKey, axis: Boolean = triggerAxis) {
        val was = triggerKey || triggerAxis
        triggerKey = key; triggerAxis = axis
        val now = key || axis
        if (now && !was) { cancelled = false; model.talkDown() }
        if (!now && was) { if (!cancelled) model.talkUp(); cancelled = false }
    }

    // The controller: the right trigger is the talk button (hold, talk, let go), and any other key pressed while
    // it is held cancels what was said. The left shoulder button silences the reading.
    override fun dispatchKeyEvent(e: KeyEvent): Boolean {
        if (e.keyCode == KeyEvent.KEYCODE_BUTTON_R2) {
            if (e.action == KeyEvent.ACTION_DOWN) trigger(key = true)
            if (e.action == KeyEvent.ACTION_UP) trigger(key = false)
            return true
        }
        // The volume keys are not a change of mind.
        val volume = e.keyCode == KeyEvent.KEYCODE_VOLUME_UP || e.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN || e.keyCode == KeyEvent.KEYCODE_VOLUME_MUTE
        if ((triggerKey || triggerAxis) && !volume) {
            if (e.action == KeyEvent.ACTION_DOWN && !cancelled) cancelTalk()
            return true   // the key cancels and does nothing else, down or up
        }
        if (e.keyCode == KeyEvent.KEYCODE_BUTTON_L1) {
            if (e.action == KeyEvent.ACTION_UP) model.hush()
            return true
        }
        return super.dispatchKeyEvent(e)
    }

    // A trigger is also an axis (GAS on some controllers, RTRIGGER on others): past half way it is held, and it
    // is let go below a quarter. The other trigger pulled while talking cancels, like a key.
    override fun dispatchGenericMotionEvent(e: MotionEvent): Boolean {
        if (e.isFromSource(InputDevice.SOURCE_JOYSTICK) && e.actionMasked == MotionEvent.ACTION_MOVE) {
            val right = maxOf(e.getAxisValue(MotionEvent.AXIS_GAS), e.getAxisValue(MotionEvent.AXIS_RTRIGGER))
            if (!triggerAxis && right >= 0.5f) trigger(axis = true)
            if (triggerAxis && right <= 0.25f) trigger(axis = false)
            val left = maxOf(e.getAxisValue(MotionEvent.AXIS_BRAKE), e.getAxisValue(MotionEvent.AXIS_LTRIGGER)) >= 0.5f
            if (left && !otherTrigger && (triggerKey || triggerAxis) && !cancelled) cancelTalk()
            otherTrigger = left
        }
        return super.dispatchGenericMotionEvent(e)
    }
}
