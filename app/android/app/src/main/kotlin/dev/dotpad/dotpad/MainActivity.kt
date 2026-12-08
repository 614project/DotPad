package dev.dotpad.dotpad

import android.os.Build
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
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
 * The .NET runtime that runs on the device (see scripts/prepare-android-runtime.sh).
 *
 * The native host is packaged as lib/<abi>/libdotpadhost.so, because Android only executes files from the
 * app's native library directory. The runtime itself ships as assets/dotnet/<abi>.zip and is unpacked into
 * the app's files directory once per installed version; the host loads it from there with dlopen.
 */
object DotnetRuntime {
    private const val ASSET_DIR = "dotnet"

    /** Returns the paths the Dart side needs to start DotPad.Server, or null if this device's ABI has no runtime. */
    fun prepare(activity: FlutterActivity): Map<String, String>? {
        val context = activity.applicationContext
        val available = context.assets.list(ASSET_DIR)?.toSet() ?: emptySet()
        val abi = Build.SUPPORTED_ABIS.firstOrNull { "$it.zip" in available } ?: return null
        val host = File(context.applicationInfo.nativeLibraryDir, "libdotpadhost.so")
        if (!host.exists()) return null

        @Suppress("DEPRECATION")
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        val stamp = "$abi ${pkg.lastUpdateTime}"
        val root = File(context.filesDir, "dotnet")
        val stampFile = File(root, ".stamp")
        if (!stampFile.exists() || stampFile.readText() != stamp) {
            val staging = File(context.filesDir, "dotnet.tmp")
            staging.deleteRecursively()
            staging.mkdirs()
            val base = staging.canonicalPath + File.separator
            ZipInputStream(context.assets.open("$ASSET_DIR/$abi.zip").buffered(1 shl 16)).use { zip ->
                val buffer = ByteArray(1 shl 16)
                while (true) {
                    val entry = zip.nextEntry ?: break
                    val target = File(staging, entry.name)
                    require(target.canonicalPath.startsWith(base)) { "bad entry ${entry.name}" }
                    if (entry.isDirectory) {
                        target.mkdirs()
                    } else {
                        target.parentFile?.mkdirs()
                        target.outputStream().use { out ->
                            while (true) {
                                val n = zip.read(buffer)
                                if (n < 0) break
                                out.write(buffer, 0, n)
                            }
                        }
                    }
                }
            }
            File(staging, ".stamp").writeText(stamp)
            root.deleteRecursively()
            if (!staging.renameTo(root)) throw IllegalStateException("could not install the .NET runtime")
        }

        val framework = File(root, "shared/Microsoft.NETCore.App").listFiles()?.maxByOrNull { it.name }
            ?: throw IllegalStateException("the .NET runtime is incomplete")
        val tmp = File(context.cacheDir, "dotpad").apply { mkdirs() }
        return mapOf(
            "host" to host.absolutePath,
            "dotnetRoot" to root.absolutePath,
            "server" to File(root, "server/DotPad.Server.dll").absolutePath,
            "libraryPath" to framework.absolutePath,
            "tmp" to tmp.absolutePath,
            "home" to context.filesDir.absolutePath,
            "abi" to abi,
        )
    }
}
