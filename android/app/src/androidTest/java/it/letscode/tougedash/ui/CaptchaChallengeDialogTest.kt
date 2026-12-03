package it.letscode.tougedash.ui

import android.net.Uri
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import java.util.Locale
import org.junit.Rule
import org.junit.Test

class CaptchaChallengeDialogTest {
    @get:Rule val compose = createComposeRule()

    @Test
    fun offlineChallengeOffersRetryAndDoesNotSubmitOnCancel() {
        val showing = mutableStateOf(true)
        compose.setContent {
            CompositionLocalProvider(LocalAppLocale provides Locale.ENGLISH) {
                if (showing.value) {
                    CaptchaChallengeDialog(
                        url = Uri.parse("https://127.0.0.1:49157"),
                        onDismiss = { showing.value = false },
                        onToken = { error("Offline CAPTCHA unexpectedly submitted") }
                    )
                }
            }
        }
        fun awaitFailure() = compose.waitUntil(15_000) {
            compose.onAllNodesWithText("Anti-bot verification failed.").fetchSemanticsNodes().isNotEmpty()
        }
        awaitFailure()
        compose.onNodeWithText("Try again").performClick()
        awaitFailure()
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Security verification").assertDoesNotExist()
    }
}
