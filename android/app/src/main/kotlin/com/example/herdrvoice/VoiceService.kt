// Keeps the app alive and quick while its screen is not in front: with this service in the foreground
// Android goes on letting it use the microphone, play the voice and keep its connection, and does not move
// it to the slow processor cores. It holds nothing itself: the model (`Hub`) does the work.
package com.example.herdrvoice

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.os.PowerManager
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/** The one model of the process, shared by the service and the screens. */
object Hub {
    /** Whether the person asked for the app on both screens. */
    val both = MutableStateFlow(false)
    /** The displays on which the app's screen is showing now. */
    val showing = MutableStateFlow<Set<Int>>(emptySet())

    private val current = MutableStateFlow<AppModel?>(null)
    /** The model in use; another one after the mode changes. */
    val models: StateFlow<AppModel?> get() = current
    @Volatile private var speech: Voice? = null

    private fun prefs(context: Context) = context.applicationContext.getSharedPreferences("herdr-voice", Context.MODE_PRIVATE)
    fun mode(context: Context): String = prefs(context).getString("mode", Mode.STANDALONE) ?: Mode.STANDALONE

    /** The speech models are loaded once and kept across a change of mode: loading them takes seconds. */
    fun voice(context: Context): Voice = speech ?: synchronized(this) {
        val app = context.applicationContext
        speech ?: Voice(app, java.io.File(app.getExternalFilesDir(null) ?: app.filesDir, "models")).also { speech = it }
    }

    fun model(context: Context): AppModel = current.value ?: synchronized(this) { current.value ?: make(context).also { current.value = it } }

    private fun make(context: Context): AppModel {
        val app = context.applicationContext
        return if (mode(app) == Mode.CLIENT) ClientModel(app, voice(app)).also { it.start() } else Model(app, voice(app)).also { it.start() }
    }

    /** Changes the mode: the model in use stops and the other kind takes its place. */
    fun setMode(context: Context, mode: String): AppModel = synchronized(this) {
        if (mode(context) == mode) return model(context)
        current.value?.shutdown()
        prefs(context).edit().putString("mode", mode).apply()
        make(context).also { current.value = it }
    }
}

class VoiceService : Service() {
    private var awake: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Listening for your agents", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, CHANNEL)
            .setContentTitle("Herdr Voice")
            .setContentText("Connected to your agents. Their replies are read aloud.")
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        // The microphone may only be named when the person has allowed it, and only while the app is in front
        // (Android restarts a service with nothing in front); without it the app still reads aloud.
        val playback = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        val granted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        try {
            startForeground(1, notification, if (granted) playback or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else playback)
        } catch (e: SecurityException) {
            try { startForeground(1, notification, playback) } catch (e: RuntimeException) { stopSelf(); return }
        } catch (e: IllegalStateException) {
            // Not allowed to come to the foreground from here; the app starts the service again when it is opened.
            stopSelf(); return
        }
        // The processor stays on with the screen off, so a reply is read when it comes and not when the device wakes.
        awake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "herdrvoice:connected").also { it.acquire() }
        Hub.model(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        awake?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "voice"
        fun start(context: Context) { context.startForegroundService(Intent(context, VoiceService::class.java)) }
    }
}
