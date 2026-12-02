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

/** The one model of the process, shared by the service and the screens. */
object Hub {
    @Volatile private var made: Model? = null
    fun model(context: Context): Model = made ?: synchronized(this) {
        made ?: Model(context.applicationContext).also { made = it; it.start() }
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
