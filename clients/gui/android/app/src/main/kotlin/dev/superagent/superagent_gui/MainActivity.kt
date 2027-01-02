package dev.superagent.superagent_gui

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
  companion object {
    private const val MAX_PENDING_DEEP_LINKS = 32
  }

  private var deepLinksChannel: MethodChannel? = null
  private val pendingDeepLinks = mutableListOf<String>()
  private var dartReadyForDeepLinks = false

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    if (savedInstanceState == null) {
      captureDeepLinkIntent(intent)
    }
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    captureDeepLinkIntent(intent)
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val channel = MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      "superagent/deep_links",
    )
    channel.setMethodCallHandler { call, result ->
      when (call.method) {
        "consumePendingDeepLinks" -> {
          dartReadyForDeepLinks = true
          val links = pendingDeepLinks.toList()
          pendingDeepLinks.clear()
          result.success(links)
        }
        else -> result.notImplemented()
      }
    }
    deepLinksChannel = channel
  }

  private fun captureDeepLinkIntent(intent: Intent?) {
    if (intent?.action != Intent.ACTION_VIEW) return
    val uri = intent.data ?: return
    if (!uri.scheme.equals("superagent", ignoreCase = true)) return
    val raw = uri.toString().trim()
    if (raw.isEmpty()) return
    if (dartReadyForDeepLinks) {
      deepLinksChannel?.invokeMethod("onDeepLink", raw)
    } else {
      if (pendingDeepLinks.size >= MAX_PENDING_DEEP_LINKS) {
        pendingDeepLinks.removeAt(0)
      }
      pendingDeepLinks.add(raw)
    }
  }
}
