package com.azusakano.yamibo_flutter

import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.webkit.CookieManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 唯一的原生桥。只做三件事，全部围绕「系统 WebView 的 Cookie 库」：
 *
 * - `getCookie`：`webview_flutter` 只暴露 setCookie / removeAllCookies，**没有读回**的口子
 *   （Android 原生 getCookie 是回调式，pigeon 没包），而站内会话 `PHPSESSID` 是 HttpOnly，
 *   用 `document.cookie` 也拿不到。所以必须自己走 CookieManager。
 * - `clearCookies`：退出登录要连 WebView 的 Cookie 库一起清，否则下次打开登录页会被判定
 *   「已登录」，换不了账号（uni 版 2026-10-23 实测）。
 * - `filesDir`：`path_provider` / `shared_preferences` 新版都依赖 jni（要真 NDK + CMake），
 *   本机 NDK 是元数据桩 ⇒ Cookie 落盘自己取目录，用 dart:io 写。
 * - `shareText`：拉起系统分享面板（不引第三方插件，一个 Intent 就够）。
 * - `openUrl`：用系统浏览器打开链接（帖子页「在浏览器打开」）。
 * - `exportFile`：把一段文本写成文件放进系统的「下载/Yamibo」。Android 10+ 走
 *   MediaStore，**不需要任何权限**；9 及以下才要 WRITE_EXTERNAL_STORAGE。
 *   可选 `subdir`，在 Yamibo 下再分一层（整机备份进 `backups`），两级都可选。
 * - `pickTextFile`：拉起系统文件选择器（SAF，零权限），读回文本内容。
 * - `pickTextFileEx`：同一个选择器，但回 `{text, name, bytes, error}`。备份导入要
 *   文件名与字节数（预览里要显示），取消 / 超限 / 读失败也要能分辨。两个入口共用
 *   一次选择，同时只允许一个待回。
 * - `ym/system_ui` 的 `setSystemBarsHidden`：阅读器沉浸全屏（API 36 上 Flutter 的
 *   `SystemUiMode` 走废弃 flag，会被系统忽略，必须用 WindowInsetsController）。
 *
 * `setCookie` 只服务于 `lib/dev/verify_login_probe.dart`（验证 HttpOnly 能否读回）。
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCookie" -> {
                        val url = call.argument<String>("url").orEmpty()
                        result.success(readCookie(url))
                    }
                    "setCookie" -> {
                        val url = call.argument<String>("url").orEmpty()
                        val value = call.argument<String>("value").orEmpty()
                        val cm = CookieManager.getInstance()
                        cm.setCookie(url, value)
                        cm.flush()
                        result.success(true)
                    }
                    "clearCookies" -> {
                        val urls = call.argument<List<String>>("urls").orEmpty()
                        result.success(clearCookies(urls))
                    }
                    "filesDir" -> result.success(filesDir.absolutePath)
                    // 拉起系统分享面板。用系统 Intent 而不是引第三方插件：
                    // 只需要「把一段文本发出去」，一个通道方法就够，省一层依赖与版本冲突。
                    "shareText" -> {
                        val text = call.argument<String>("text").orEmpty()
                        val subject = call.argument<String>("subject").orEmpty()
                        if (text.isEmpty()) {
                            result.success(false)
                        } else {
                            val send = Intent(Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(Intent.EXTRA_TEXT, text)
                                if (subject.isNotEmpty()) putExtra(Intent.EXTRA_SUBJECT, subject)
                            }
                            startActivity(Intent.createChooser(send, null))
                            result.success(true)
                        }
                    }
                    // 用系统浏览器打开 URL。外部浏览器没有本站登录态是预期结果。
                    "openUrl" -> {
                        val url = call.argument<String>("url").orEmpty()
                        if (url.isEmpty()) {
                            result.success(false)
                        } else {
                            result.success(openUrl(url))
                        }
                    }
                    // 写文件到「下载/Yamibo[/subdir]」。返回 {ok, path, error}：
                    // error = "permission" 表示 9 及以下没给存储权限，调用方给提示。
                    "exportFile" -> {
                        val name = call.argument<String>("name").orEmpty()
                        val content = call.argument<String>("content").orEmpty()
                        val mime = call.argument<String>("mime").orEmpty()
                        val subdir = call.argument<String>("subdir").orEmpty()
                        result.success(exportToDownloads(name, content, mime, subdir))
                    }
                    // 系统文件选择器（零权限）。选中后把文本内容回传；取消返回 null。
                    "pickTextFile" -> launchPick(result, asExtended = false)
                    // 同一个选择器，回 {text, name, bytes, error}：导入预览要文件名与大小。
                    "pickTextFileEx" -> launchPick(result, asExtended = true)
                    else -> result.notImplemented()
                }
            }

        // 阅读器沉浸态。Flutter 的 SystemUiMode 在 targetSdk 36 / Android 16 上
        // 走的是已废弃的 setSystemUiVisibility，会被系统忽略，所以这里直接操作
        // WindowInsetsController（API 30+）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SYSTEM_UI_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setSystemBarsHidden" -> {
                        val hidden = call.argument<Boolean>("hidden") ?: false
                        setSystemBarsHidden(hidden)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // 下载前台服务（第十九期）：只为「退到后台 / 熄屏还接着下」。
        // Dart 侧只管推文案：start / update 都等价于「带上新文案起服务」，
        // stop = 停服务（通知随之消失）。
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DOWNLOAD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start", "update" -> {
                        val text = call.argument<String>("text").orEmpty()
                        if (text.isEmpty()) {
                            DownloadForegroundService.cancel(this)
                            result.success(false)
                        } else {
                            result.success(pushDownload(text))
                        }
                    }
                    "stop" -> {
                        DownloadForegroundService.cancel(this)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * 起前台服务。两件事要在这里兜住：
     * * Android 13 起通知要用户授权（拒绝也不影响下载，只是看不到进度条），
     *   第一次进来顺手申请一次，不阻塞调用；
     * * Android 12 起「从后台起前台服务」会被系统拒。用户点下载时应用在前台，
     *   正常不会命中；万一命中就返回 false，Dart 侧当「没开成通知」继续下。
     */
    private fun pushDownload(text: String): Boolean {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                android.content.pm.PackageManager.PERMISSION_GRANTED
            ) {
                requestPermissions(
                    arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                    NOTIFICATION_REQUEST,
                )
            }
        } catch (e: Throwable) {
            // 申请失败不影响下载
        }
        return try {
            DownloadForegroundService.push(this, text)
            true
        } catch (e: Throwable) {
            false
        }
    }

    /** 文件选择器的回调载体：一次只允许有一个待回。 */
    private var pendingPick: MethodChannel.Result? = null

    /** `pickTextFileEx` 的待回载体，与 `pendingPick` 互斥。 */
    private var pendingPickEx: MethodChannel.Result? = null

    /**
     * 拉起系统文件选择器。
     *
     * `asExtended = false` 走老口径：选中回文本、取消回 null、读失败回 error。
     * `asExtended = true` 回 `{text, name, bytes, error}`，取消 / 超限 / 读失败都不抛，
     * 由 Dart 侧按 error 出提示，三种失败分得清。
     */
    private fun launchPick(result: MethodChannel.Result, asExtended: Boolean) {
        // 来新的就把前一个按「取消」回掉，不留悬挂的 Result（会一直等）。
        pendingPick?.success(null)
        pendingPick = null
        pendingPickEx?.success(pickExResult("", "", 0, "cancel"))
        pendingPickEx = null
        if (asExtended) pendingPickEx = result else pendingPick = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(
                    Intent.EXTRA_MIME_TYPES,
                    arrayOf(
                        "application/json",
                        "text/plain",
                        "application/octet-stream",
                    ),
                )
            }
            startActivityForResult(intent, PICK_REQUEST)
        } catch (e: Throwable) {
            pendingPick = null
            pendingPickEx = null
            if (asExtended) {
                result.success(pickExResult("", "", 0, "launch"))
            } else {
                result.error("launch", e.message, null)
            }
        }
    }

    /** `pickTextFileEx` 的回包：四个字段固定，不省略 key。 */
    private fun pickExResult(
        text: String,
        name: String,
        bytes: Int,
        error: String,
    ): Map<String, Any?> = mapOf(
        "text" to text,
        "name" to name,
        "bytes" to bytes,
        "error" to error,
    )

    /**
     * 文件选择器的结果。`FlutterActivity` 继承的是 Activity 而不是
     * ComponentActivity，用不了 `registerForActivityResult`，所以走
     * `startActivityForResult` + 这个回调（API 30 起标记废弃，但行为稳定）。
     */
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_REQUEST) return
        val legacy = pendingPick
        val extended = pendingPickEx
        if (legacy == null && extended == null) return
        pendingPick = null
        pendingPickEx = null
        val uri = if (resultCode == RESULT_OK) data?.data else null
        if (uri == null) {
            legacy?.success(null)
            extended?.success(pickExResult("", "", 0, "cancel"))
            return
        }
        try {
            val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            when {
                bytes == null -> {
                    legacy?.success(null)
                    extended?.success(pickExResult("", "", 0, "read"))
                }
                bytes.size > MAX_IMPORT_BYTES -> {
                    legacy?.success(null)
                    extended?.success(pickExResult("", "", bytes.size, "tooLarge"))
                }
                else -> {
                    val text = String(bytes, Charsets.UTF_8)
                    legacy?.success(text)
                    extended?.success(
                        pickExResult(text, queryDisplayName(uri) ?: "", bytes.size, ""),
                    )
                }
            }
        } catch (e: Throwable) {
            legacy?.error("read", e.message, null)
            extended?.success(pickExResult("", "", 0, "read"))
        }
    }

    /**
     * 写文件到公共「下载」目录下的 Yamibo（可选再分一层 [subdir]）。
     *
     * Android 10+ 走 MediaStore（分区存储下的正路），不申请任何权限；
     * 9 及以下直接写公共目录，需要 WRITE_EXTERNAL_STORAGE，没有就先申请并回
     * `permission`，让用户点第二次。
     *
     * 重名不覆盖：MediaStore 由系统顺延，老系统自己加 `(1) (2)`。
     */
    private fun exportToDownloads(
        name: String,
        content: String,
        mime: String,
        subdir: String,
    ): Map<String, Any?> {
        if (name.isEmpty()) return mapOf("ok" to false, "error" to "name")
        val type = mime.ifEmpty { "application/json" }
        val bytes = content.toByteArray(Charsets.UTF_8)
        val extra = sanitizeSubdir(subdir)
        val relDir = if (extra.isEmpty()) {
            Environment.DIRECTORY_DOWNLOADS + "/" + DOWNLOAD_SUBDIR
        } else {
            Environment.DIRECTORY_DOWNLOADS + "/" + DOWNLOAD_SUBDIR + "/" + extra
        }
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val resolver = contentResolver
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                    put(MediaStore.MediaColumns.MIME_TYPE, type)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, relDir)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: return mapOf("ok" to false, "error" to "insert")
                resolver.openOutputStream(uri)?.use { it.write(bytes) }
                val done = ContentValues().apply {
                    put(MediaStore.MediaColumns.IS_PENDING, 0)
                }
                resolver.update(uri, done, null, null)
                // 系统可能把同名文件改成 "xxx (1).json"，报真实名字回去。
                val actual = queryDisplayName(uri) ?: name
                mapOf("ok" to true, "path" to "$relDir/$actual")
            } else {
                if (checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                    PackageManager.PERMISSION_GRANTED
                ) {
                    requestPermissions(
                        arrayOf(android.Manifest.permission.WRITE_EXTERNAL_STORAGE),
                        STORAGE_REQUEST,
                    )
                    return mapOf("ok" to false, "error" to "permission")
                }
                @Suppress("DEPRECATION")
                val dir = File(
                    File(
                        Environment.getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_DOWNLOADS,
                        ),
                        DOWNLOAD_SUBDIR,
                    ),
                    extra,
                )
                // 两级都要建：`backups` 这一层可能还不存在，不 mkdirs 会写失败。
                dir.mkdirs()
                var target = File(dir, name)
                var i = 1
                while (target.exists()) {
                    val base = name.substringBeforeLast('.', name)
                    val ext = name.substringAfterLast('.', "")
                    val suffix = if (ext.isEmpty()) "$base ($i)" else "$base ($i).$ext"
                    target = File(dir, suffix)
                    i += 1
                }
                target.writeBytes(bytes)
                mapOf("ok" to true, "path" to target.absolutePath)
            }
        } catch (e: Throwable) {
            mapOf("ok" to false, "error" to (e.message ?: "io"))
        }
    }

    /**
     * 只留安全的一段目录名：去掉首尾斜杠，丢掉空段与 `.` / `..`。
     *
     * 传进来的都是我们自己写死的名字（`backups`），这只是不许它把文件写到
     * 「下载/Yamibo」之外。
     */
    private fun sanitizeSubdir(raw: String): String =
        raw.split('/', '\\')
            .map { it.trim() }
            .filter { it.isNotEmpty() && it != "." && it != ".." }
            .joinToString("/")

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        } catch (e: Throwable) {
            null
        }
    }

    private fun setSystemBarsHidden(hidden: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val controller = window.insetsController ?: return
            if (hidden) {
                controller.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                controller.hide(WindowInsets.Type.systemBars())
            } else {
                controller.show(WindowInsets.Type.systemBars())
            }
            return
        }
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = if (hidden) {
            View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_FULLSCREEN or
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
        } else {
            0
        }
    }

    /** 拉起系统浏览器。无应用可处理 / 被系统拒绝时返回 false，调用方给人话提示。 */
    private fun openUrl(url: String): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (e: Throwable) {
            false
        }
    }

    private fun readCookie(url: String): String {
        return try {
            val cm = CookieManager.getInstance()
            cm.flush()
            cm.getCookie(url) ?: ""
        } catch (e: Throwable) {
            ""
        }
    }

    /**
     * 逐个 cookie 写 Max-Age=0，仍残留就整体 removeAllCookies，最后 flush() 落盘。
     * 本客户端只访问 yamibo.com 域，整体清空不会误伤。
     * 返回清完后仍然读得到的 URL 数（0 = 清干净）。
     */
    private fun clearCookies(urls: List<String>): Int {
        return try {
            val cm = CookieManager.getInstance()
            for (url in urls) {
                val raw = try {
                    cm.getCookie(url)
                } catch (e: Throwable) {
                    null
                }
                if (raw.isNullOrEmpty()) continue
                for (pair in raw.split(";")) {
                    val name = pair.split("=")[0].trim()
                    if (name.isEmpty()) continue
                    try {
                        cm.setCookie(url, "$name=; Max-Age=0; Path=/")
                        cm.setCookie(url, "$name=; Max-Age=0; Path=/; Domain=.yamibo.com")
                    } catch (e: Throwable) {
                        // 单个 cookie 清不掉不影响其余
                    }
                }
            }
            var left = 0
            for (url in urls) {
                val raw = try {
                    cm.getCookie(url)
                } catch (e: Throwable) {
                    null
                }
                if (!raw.isNullOrEmpty()) left += 1
            }
            if (left > 0) {
                try {
                    cm.removeAllCookies(null)
                } catch (e: Throwable) {
                }
                left = 0
            }
            cm.flush()
            left
        } catch (e: Throwable) {
            -1
        }
    }

    companion object {
        const val CHANNEL = "ym/native"
        const val SYSTEM_UI_CHANNEL = "ym/system_ui"
        const val DOWNLOAD_CHANNEL = "ym/download_foreground"
        const val NOTIFICATION_REQUEST = 1001
        const val STORAGE_REQUEST = 1002
        const val PICK_REQUEST = 1003
        const val DOWNLOAD_SUBDIR = "Yamibo"

        /** 导入文件的大小上限：合集 JSON 只有几 KB，超过这个数一律当垃圾。 */
        const val MAX_IMPORT_BYTES = 4 * 1024 * 1024
    }
}
