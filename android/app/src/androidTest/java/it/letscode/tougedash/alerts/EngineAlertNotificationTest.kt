package it.letscode.tougedash.alerts

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.media.AudioAttributes
import android.os.Build
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import it.letscode.tougedash.data.local.TougeDashDatabase
import it.letscode.tougedash.history.IncidentCaptureEngine
import it.letscode.tougedash.model.ActiveAlert
import it.letscode.tougedash.model.IncidentKind
import it.letscode.tougedash.model.IncidentSeverity
import it.letscode.tougedash.model.TelemetrySnapshot
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class EngineAlertNotificationTest {
    @Test
    fun sustainedOverboostPostsAnAlarmButRepeatingOneFrameDoesNot() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        if (Build.VERSION.SDK_INT >= 33) {
            InstrumentationRegistry.getInstrumentation().uiAutomation.grantRuntimePermission(
                context.packageName, Manifest.permission.POST_NOTIFICATIONS
            )
        }
        val manager = context.getSystemService(NotificationManager::class.java)
        val notifier = EngineAlertNotifier(context)
        val posted = mutableListOf<ActiveAlert>()
        val database = Room.inMemoryDatabaseBuilder(context, TougeDashDatabase::class.java).build()
        val engine = IncidentCaptureEngine(database.dao(), Json, { alert ->
            posted += alert
            notifier.show(alert)
        })
        val now = System.currentTimeMillis()
        val overboost = TelemetrySnapshot(boostBar = 1.8, updatedAt = now)
        val notificationId = 1_000 + IncidentKind.OVERBOOST.ordinal

        try {
            engine.record("test-logger", "test-drive", overboost, now = now)
            engine.record("test-logger", "test-drive", overboost, now = now + 600)
            assertTrue(posted.isEmpty())
            engine.record("test-logger", "test-drive", overboost.copy(updatedAt = now + 600), now = now + 600)

            val alert = posted.single()
            assertEquals(IncidentKind.OVERBOOST, alert.kind)
            assertEquals(IncidentSeverity.CRITICAL, alert.severity)
            val notification = withTimeout(5_000) {
                var result = manager.activeNotifications.firstOrNull { it.id == notificationId }
                while (result == null) {
                    delay(30)
                    result = manager.activeNotifications.firstOrNull { it.id == notificationId }
                }
                result.notification
            }
            assertEquals(Notification.CATEGORY_ALARM, notification.category)
            val channel = manager.getNotificationChannel(notification.channelId)
            assertEquals(NotificationManager.IMPORTANCE_HIGH, channel.importance)
            assertEquals(AudioAttributes.USAGE_ALARM, channel.audioAttributes.usage)
            assertNotNull(channel.sound)
        } finally {
            manager.cancel(notificationId)
            database.close()
        }
    }
}
