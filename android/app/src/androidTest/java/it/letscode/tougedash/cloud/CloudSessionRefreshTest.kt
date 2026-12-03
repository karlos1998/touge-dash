package it.letscode.tougedash.cloud

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class CloudSessionRefreshTest {
    private val original = CloudAuthSession(
        accessToken = "expired",
        accessTokenExpiresAt = "2020-01-01T00:00:00Z",
        refreshToken = "still-valid",
        account = CloudAccount("driver-1", "driver@example.test", "Driver")
    )

    @Test
    fun keepsSessionUntilApiExplicitlyRejectsIt() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val preferenceName = "cloud-session-test-${UUID.randomUUID()}"
        try {
            MockWebServer().use { server ->
                val baseUrl = server.url("/").toString().replace("localhost", "127.0.0.1")
                fun repository() = CloudAuthRepository(context, Json, baseUrl, preferenceName)
                var auth = repository()
                server.enqueue(MockResponse().setBody(Json.encodeToString(original)))
                assertTrue(auth.login("driver@example.test", "secret", "test-token"))
                assertEquals("/api/v1/auth/login", server.takeRequest().path)

                val wrongAccount = original.copy(account = CloudAccount("driver-2", "other@example.test", "Other"))
                val failedResponses = listOf(503 to "{}", 401 to "{}", 200 to "{}", 200 to Json.encodeToString(wrongAccount))
                var retryKey: String? = null
                for ((status, body) in failedResponses) {
                    server.enqueue(MockResponse().setResponseCode(status).setBody(body))
                    assertTrue(runCatching { auth.request("/api/v1/me") }.isFailure)
                    val request = server.takeRequest()
                    assertEquals("/api/v1/auth/refresh", request.path)
                    retryKey = retryKey ?: request.getHeader("Idempotency-Key")
                    assertNotNull(retryKey)
                    assertEquals(retryKey, request.getHeader("Idempotency-Key"))
                    assertEquals(original.copy(refreshRequestId = retryKey), auth.session.value)
                    auth = repository()
                    assertEquals(original.copy(refreshRequestId = retryKey), auth.session.value)
                }

                val refreshed = original.copy(accessToken = "renewed", accessTokenExpiresAt = "2099-01-01T00:00:00Z", refreshToken = "rotated")
                server.enqueue(MockResponse().setBody(Json.encodeToString(refreshed)))
                server.enqueue(MockResponse().setBody("{}"))
                auth.request("/api/v1/me")
                val retry = server.takeRequest()
                assertEquals("/api/v1/auth/refresh", retry.path)
                assertEquals(retryKey, retry.getHeader("Idempotency-Key"))
                assertEquals("Bearer renewed", server.takeRequest().getHeader("Authorization"))
                assertEquals(refreshed, repository().session.value)

                server.enqueue(MockResponse().setResponseCode(401).setBody("{}"))
                server.enqueue(MockResponse().setResponseCode(401).setBody("""{"code":"invalid_refresh_token"}"""))
                assertTrue(runCatching { auth.request("/api/v1/me") }.isFailure)
                assertEquals("/api/v1/me", server.takeRequest().path)
                assertEquals("/api/v1/auth/refresh", server.takeRequest().path)
                assertFalse(auth.isAuthenticated)
                assertFalse(repository().isAuthenticated)
            }
        } finally {
            context.deleteSharedPreferences(preferenceName)
        }
    }
}
