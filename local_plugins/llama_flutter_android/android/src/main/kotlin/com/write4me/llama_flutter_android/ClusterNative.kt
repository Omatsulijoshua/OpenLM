package com.write4me.llama_flutter_android

import android.content.Context
import android.os.Build
import java.io.File

/** JNI entry points for the phone cluster (llama.cpp's RPC backend). */
object ClusterNative {
    init {
        System.loadLibrary("llama_jni")
    }

    /**
     * Sets the workers the next model load spreads its layers across. Each
     * worker gets a share of the offloaded layers by its weight (e.g. free
     * RAM); this phone keeps a share by [localWeight]. An empty list turns
     * cluster mode off. Every endpoint must already be reachable: llama.cpp
     * aborts the process if it can't connect.
     */
    external fun nativeSetCluster(endpoints: Array<String>, weights: FloatArray, localWeight: Float)

    /**
     * Serves this phone's CPU to a coordinator. Blocks for as long as the
     * server runs; returns why it stopped if it couldn't start.
     */
    external fun nativeServe(libDir: String, endpoint: String, cacheDir: String, nThreads: Long): String?

    /** "<buffer name>\t<MiB>" lines: where the last load put its weights. */
    external fun nativeLastLoadBuffers(): String

    /** Worker: the connected master's address, or null. */
    external fun nativeWorkerPeer(): String?

    /** Memory read speed in GB/s; ranks phones by how fast they generate. */
    external fun nativeMemBandwidth(threads: Int): Double

    /**
     * Colon-separated native library search paths: extracted `nativeLibraryDir`
     * followed by `<apk>!/lib/<abi>` entries for Play Store split APKs where
     * `extractNativeLibs=false` (Android 15 16 KB page alignment).
     */
    fun nativeBackendSearchPaths(context: Context): String {
        val paths = LinkedHashSet<String>()
        val info = context.applicationInfo
        if (!info.nativeLibraryDir.isNullOrBlank()) {
            paths.add(info.nativeLibraryDir)
        }
        val abis = Build.SUPPORTED_ABIS?.filter { it.isNotBlank() } ?: emptyList()
        val apks = buildList {
            if (!info.sourceDir.isNullOrBlank()) add(info.sourceDir)
            info.splitSourceDirs?.filter { it.isNotBlank() }?.let { addAll(it) }
        }
        for (apk in apks) {
            for (abi in abis) {
                paths.add("$apk!/lib/$abi")
            }
        }
        return paths.joinToString(":")
    }

    /**
     * Fast cores this process may run on. A foreground service only gets
     * some of the cores (e.g. 4 little + 2 big on a Snapdragon 845), and
     * ggml threads wait for each other every step, so use one thread per
     * *available* fast core, never more. 8 threads on a Poco F1 worker ran
     * at 0.1 tok/s; 2 ran at 3 tok/s.
     */
    fun fastCoreCount(): Int {
        val allowed = File("/proc/self/status").readLines()
            .firstOrNull { it.startsWith("Cpus_allowed_list:") }
            ?.substringAfter(':')?.trim()
            ?.split(',')
            ?.flatMap { range ->
                val (a, b) = (range.split('-') + range).let { it[0] to it[1] }
                (a.trim().toInt()..b.trim().toInt()).toList()
            }
            ?: (0 until Runtime.getRuntime().availableProcessors()).toList()
        val maxFreq = allowed.associateWith { cpu ->
            File("/sys/devices/system/cpu/cpu$cpu/cpufreq/cpuinfo_max_freq")
                .takeIf { it.canRead() }?.readText()?.trim()?.toLongOrNull() ?: 0L
        }
        val top = maxFreq.values.maxOrNull() ?: 0L
        val fast = if (top > 0) maxFreq.count { it.value >= top * 0.8 } else allowed.size / 2
        return fast.coerceIn(2, 6)
    }
}
