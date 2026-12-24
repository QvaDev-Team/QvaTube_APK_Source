package net.qvatube.app

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.webkit.CookieManager
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

internal class CardCheckoutViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val url = (args as? Map<*, *>)?.get("url") as? String ?: ""
        return CardCheckoutView(context, url)
    }
}

@SuppressLint("SetJavaScriptEnabled")
private class CardCheckoutView(context: Context, url: String) : PlatformView {
    private val container = FrameLayout(context).apply { setBackgroundColor(Color.WHITE) }
    private val progress = ProgressBar(context)
    private val message = TextView(context).apply {
        text = "Cargando el pago…"
        setTextColor(Color.DKGRAY)
        gravity = Gravity.CENTER
        textSize = 16f
    }
    private val status = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        setPadding(24, 24, 24, 24)
        addView(progress)
        addView(message)
    }
    private val webView = runCatching { WebView(context) }.getOrNull()
    private var failed = false

    init {
        webView?.let { container.addView(it, -1, -1) }
        container.addView(status, FrameLayout.LayoutParams(-1, -1).apply {
            gravity = Gravity.CENTER
        })
        if (webView == null || !url.startsWith("https://")) {
            showError()
        } else {
            webView.visibility = View.INVISIBLE
            webView.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = true
                allowFileAccess = false
                allowContentAccess = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            }
            CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true)
            webView.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    return when (request.url.scheme) {
                        "https" -> false
                        "http", "file", "content", "data", "javascript" -> true
                        else -> {
                            if (request.isForMainFrame && request.hasGesture()) {
                                runCatching {
                                    context.startActivity(
                                        Intent(Intent.ACTION_VIEW, request.url)
                                            .addCategory(Intent.CATEGORY_BROWSABLE)
                                    )
                                }
                            }
                            true
                        }
                    }
                }

                override fun onPageFinished(view: WebView, url: String) {
                    if (!failed) {
                        status.visibility = View.GONE
                        view.visibility = View.VISIBLE
                    }
                }

                override fun onReceivedError(
                    view: WebView,
                    request: WebResourceRequest,
                    error: WebResourceError
                ) {
                    if (request.isForMainFrame) showError()
                }

                override fun onReceivedHttpError(
                    view: WebView,
                    request: WebResourceRequest,
                    errorResponse: WebResourceResponse
                ) {
                    if (request.isForMainFrame) showError()
                }
            }
            webView.loadUrl(url)
        }
    }

    private fun showError() {
        failed = true
        webView?.visibility = View.INVISIBLE
        status.visibility = View.VISIBLE
        progress.visibility = View.GONE
        message.text = "No se pudo cargar el pago. Ábrelo en el navegador."
    }

    override fun getView(): View = container

    override fun dispose() {
        container.removeAllViews()
        webView?.stopLoading()
        webView?.destroy()
    }
}
