package dev.dotpad.dotpad

import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.util.zip.ZipInputStream

class MainActivity : FlutterActivity() {
    /**
     * The engine holds back keyboard insets while the keyboard animates (Android 11+). If the app goes to the
     * background in the middle of that animation, the animation never ends and Flutter keeps the half-way
     * keyboard height: the key bar floats at mid-screen with no keyboard. Once the window is back, hand the
     * real insets to Flutter when no keyboard is showing.
     */
    private val resyncInsets = Runnable {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return@Runnable
        val decor = window?.decorView ?: return@Runnable
        val flutterView = findFlutterView(decor) ?: return@Runnable
        val insets = flutterView.rootWindowInsets ?: return@Runnable
        if (!insets.isVisible(WindowInsets.Type.ime())) {
            flutterView.onApplyWindowInsets(insets)
        }
    }

    private fun resyncInsetsSoon() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val decor = window?.decorView ?: return
        decor.removeCallbacks(resyncInsets)
        decor.postDelayed(resyncInsets, 400)
    }

    private fun findFlutterView(view: View): FlutterView? {
        if (view is FlutterView) return view
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                findFlutterView(view.getChildAt(i))?.let { return it }
            }
        }
        return null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Lay the window out over the camera cutout as well (the themes ask for it too), so that full screen leaves
        // no empty strip where the status bar was.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                } else {
                    WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        resyncInsetsSoon()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) resyncInsetsSoon()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dotpad/runtime").setMethodCallHandler { call, result ->
            when (call.method) {
                "prepare" -> Thread {
                    try {
                        val info = DotnetRuntime.prepare(this)
                        runOnUiThread { result.success(info) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("runtime", e.message ?: e.toString(), null) }
                    }
                }.start()
                else -> result.notImplemented()
            }
        }
    }
}

/**
 * What the Dart side needs to run DotPad.Server on the device (see scripts/prepare-android-runtime.sh).
 *
 * The native host and OpenSSL are packaged as native libraries (lib/<abi>/lib…so), because Android only executes and loads native
 * code from the app's native library directory. The server ships as assets/dotnet/<abi>.server.zip and is unpacked
 * into the app's files directory once per installed version. The .NET runtime is not in the APK: the Dart side
 * downloads what assets/dotnet/<abi>.runtime.json lists into files/dotnet the first time, and keeps it across
 * app updates.
 */
object DotnetRuntime {
    private const val ASSET_DIR = "dotnet"

    /** Returns the paths the Dart side needs to start DotPad.Server, or null if this device's ABI has no runtime. */
    fun prepare(activity: FlutterActivity): Map<String, String>? {
        val context = activity.applicationContext
        val available = context.assets.list(ASSET_DIR)?.toSet() ?: emptySet()
        val abi = Build.SUPPORTED_ABIS.firstOrNull { "$it.server.zip" in available } ?: return null
        val libraryDir = context.applicationInfo.nativeLibraryDir
        val host = File(libraryDir, "libdotpadhost.so")
        if (!host.exists()) return null

        @Suppress("DEPRECATION")
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        val stamp = "$abi ${pkg.lastUpdateTime}"
        val server = File(context.filesDir, "server")
        val stampFile = File(server, ".stamp")
        if (!stampFile.exists() || stampFile.readText() != stamp) {
            val staging = File(context.filesDir, "server.tmp")
            staging.deleteRecursively()
            staging.mkdirs()
            unzip(context.assets.open("$ASSET_DIR/$abi.server.zip"), staging)
            File(staging, ".stamp").writeText(stamp)
            server.deleteRecursively()
            if (!staging.renameTo(server)) throw IllegalStateException("could not install DotPad.Server")
        }

        val manifest = context.assets.open("$ASSET_DIR/$abi.runtime.json").bufferedReader().use { it.readText() }
        val tmp = File(context.cacheDir, "dotpad").apply { mkdirs() }
        return mapOf(
            "host" to host.absolutePath,
            "dotnetRoot" to File(context.filesDir, "dotnet").absolutePath,
            "manifest" to manifest,
            "server" to File(server, "DotPad.Server.dll").absolutePath,
            "libraryDir" to libraryDir,
            "tmp" to tmp.absolutePath,
            "home" to context.filesDir.absolutePath,
            "abi" to abi,
        )
    }

    private fun unzip(input: InputStream, target: File) {
        val base = target.canonicalPath + File.separator
        ZipInputStream(input.buffered(1 shl 16)).use { zip ->
            val buffer = ByteArray(1 shl 16)
            while (true) {
                val entry = zip.nextEntry ?: break
                val file = File(target, entry.name)
                require(file.canonicalPath.startsWith(base)) { "bad entry ${entry.name}" }
                if (entry.isDirectory) {
                    file.mkdirs()
                } else {
                    file.parentFile?.mkdirs()
                    file.outputStream().use { out ->
                        while (true) {
                            val n = zip.read(buffer)
                            if (n < 0) break
                            out.write(buffer, 0, n)
                        }
                    }
                }
            }
        }
    }
}
