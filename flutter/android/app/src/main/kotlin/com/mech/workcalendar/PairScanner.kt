package com.mech.workcalendar

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.webkit.*
import java.io.ByteArrayInputStream

/** Local, isolated scanner. Only the camera is shared with the bundled page. */
class PairScanner : Activity() {
    private val origin = "https://appassets.androidplatform.net/"
    private var scanner: WebView? = null

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            openCamera()
        } else requestPermissions(arrayOf(Manifest.permission.CAMERA), 401)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code != 401) return
        if (results.firstOrNull() == PackageManager.PERMISSION_GRANTED) openCamera()
        else {
            setResult(RESULT_FIRST_USER)
            finish()
        }
    }

    private fun openCamera() {
        val view = WebView(this)
        scanner = view
        setContentView(view)
        view.settings.apply {
            allowFileAccess = false
            allowContentAccess = false
            javaScriptEnabled = true
            mediaPlaybackRequiresUserGesture = false
            // All URLs, including subresources, are served or denied locally.
            domStorageEnabled = false
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(v: WebView, req: WebResourceRequest) = true
            override fun shouldInterceptRequest(v: WebView, req: WebResourceRequest): WebResourceResponse {
                return when (req.url.toString()) {
                    origin+"scan.html" -> WebResourceResponse("text/html","utf-8",assets.open("scan.html"))
                    origin+"jsqr.min.js" -> WebResourceResponse("application/javascript","utf-8",assets.open("jsqr.min.js"))
                    else -> WebResourceResponse("text/plain","utf-8",403,"Forbidden",emptyMap(),ByteArrayInputStream(byteArrayOf()))
                }
            }
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onPermissionRequest(req: PermissionRequest) {
                val video = PermissionRequest.RESOURCE_VIDEO_CAPTURE
                if (req.origin.toString().trimEnd('/') == origin.trimEnd('/') &&
                    req.resources.contentEquals(arrayOf(video)) && !isFinishing) req.grant(arrayOf(video))
                else req.deny()
            }
        }
        view.addJavascriptInterface(object {
            @JavascriptInterface fun finish(text: String) {
                runOnUiThread {
                    if (text.startsWith("WC1|") && text.length <= 134) {
                        setResult(RESULT_OK, Intent().putExtra("pair", text))
                    }
                    this@PairScanner.finish()
                }
            }
        }, "Pairing")
        view.loadUrl(origin+"scan.html")
    }

    override fun onStop() {
        if (scanner != null && !isFinishing) finish()
        super.onStop()
    }

    override fun onDestroy() {
        scanner?.apply {
            (parent as? android.view.ViewGroup)?.removeView(this)
            removeJavascriptInterface("Pairing")
            stopLoading()
            destroy()
        }
        scanner = null
        super.onDestroy()
    }
}
