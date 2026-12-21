package app.pepehub.pepehub

import android.app.Activity
import android.content.Intent
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.auth.GoogleAuthUtil
import com.google.android.gms.common.api.Scope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Access to the user's Google Drive for backups: only the files PepeHub
 * creates (drive.file). The system account chooser asks once; later calls
 * return a fresh access token without any window. No token is stored here:
 * Google Play services keeps the grant.
 */
class GoogleDriveChannel(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "app.pepehub/google-drive")
    private var owner = java.lang.ref.WeakReference<Activity>(null)
    private var pending: MethodChannel.Result? = null
    private val requestCode = 46901
    private val scope = Scope("https://www.googleapis.com/auth/drive.file")

    fun attach(activity: Activity) { owner = java.lang.ref.WeakReference(activity) }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "token" -> token(call.argument<Boolean>("interactive") == true, result)
                "signOut" -> signOut(call.argument<String>("token"), result)
                else -> result.notImplemented()
            }
        }
    }

    private fun token(interactive: Boolean, result: MethodChannel.Result) {
        val activity = owner.get()
        if (activity == null) {
            result.error("no-activity", "Откройте приложение", null)
            return
        }
        if (pending != null) {
            result.error("busy", "Вход в Google уже идёт", null)
            return
        }
        val request = AuthorizationRequest.builder()
            .setRequestedScopes(listOf(scope))
            .build()
        Identity.getAuthorizationClient(activity).authorize(request)
            .addOnSuccessListener { authorization ->
                if (!authorization.hasResolution()) {
                    deliver(authorization, result)
                } else if (!interactive) {
                    // Without the user nothing is asked: not signed in.
                    result.success(null)
                } else {
                    try {
                        pending = result
                        activity.startIntentSenderForResult(
                            authorization.pendingIntent!!.intentSender,
                            requestCode, null, 0, 0, 0, null,
                        )
                    } catch (e: Exception) {
                        pending = null
                        result.error("failed", e.message ?: "Не удалось открыть вход в Google", null)
                    }
                }
            }
            .addOnFailureListener { e ->
                result.error("failed", e.message ?: "Не удалось войти в Google", null)
            }
    }

    private fun deliver(authorization: AuthorizationResult, result: MethodChannel.Result) {
        val token = authorization.accessToken
        if (token == null) {
            result.error("failed", "Google не выдал доступ", null)
            return
        }
        result.success(mapOf("token" to token, "email" to authorization.toGoogleSignInAccount()?.email))
    }

    fun onActivityResult(code: Int, resultCode: Int, data: Intent?): Boolean {
        if (code != requestCode) return false
        val result = pending ?: return true
        pending = null
        val activity = owner.get()
        if (resultCode != Activity.RESULT_OK || activity == null) {
            result.success(null)
            return true
        }
        try {
            deliver(Identity.getAuthorizationClient(activity).getAuthorizationResultFromIntent(data), result)
        } catch (e: Exception) {
            result.error("failed", e.message ?: "Не удалось войти в Google", null)
        }
        return true
    }

    /**
     * Forgets the cached [token] so the next sign-in asks again. The grant
     * itself is revoked by the Dart side at Google's revoke endpoint.
     */
    private fun signOut(token: String?, result: MethodChannel.Result) {
        val activity = owner.get()
        if (activity == null || token.isNullOrEmpty()) {
            result.success(null)
            return
        }
        val context = activity.applicationContext
        Thread {
            try {
                GoogleAuthUtil.clearToken(context, token)
            } catch (_: Exception) {
                // Nothing cached: already signed out.
            }
            activity.runOnUiThread { result.success(null) }
        }.start()
    }

    fun dispose() {
        pending?.success(null)
        pending = null
        channel.setMethodCallHandler(null)
    }
}
