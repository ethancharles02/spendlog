package io.github.ethancharles02.spendlog

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

// Sends new purchases to the cloud without the app's screen, with uploadInBackground() in main.dart.
// Android waits for an internet connection, and starts the job again if the server did not get everything.
class UploadJob : JobService() {
    private var engine: FlutterEngine? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)
        val e = FlutterEngine(applicationContext)
        engine = e
        MethodChannel(e.dartExecutor.binaryMessenger, "platform").setMethodCallHandler { call, result ->
            when (call.method) {
                "updateNotice" -> CardListener.refreshNotice(this, result)
                "done" -> {
                    result.success(null)
                    val sent = call.arguments == true
                    Handler(Looper.getMainLooper()).post {
                        if (engine === e) {
                            stop()
                            jobFinished(params, !sent)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "uploadInBackground"))
        return true
    }

    // The connection ended, the time is up, or a newer alert replaced this job.
    override fun onStopJob(params: JobParameters): Boolean {
        stop()
        return true
    }

    private fun stop() {
        engine?.destroy()
        engine = null
    }

    companion object {
        private const val ID = 1

        // Without [replace], a job that waits or runs stays as it is.
        fun schedule(context: Context, replace: Boolean = true) {
            val jobs = context.getSystemService(JobScheduler::class.java)
            if (!replace && jobs.getPendingJob(ID) != null) return
            fun job(expedited: Boolean) = JobInfo.Builder(ID, ComponentName(context, UploadJob::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .apply { if (expedited && Build.VERSION.SDK_INT >= 31) setExpedited(true) }
                .build()
            // Android refuses an expedited job when the app has used up its time for them today.
            if (jobs.schedule(job(true)) == JobScheduler.RESULT_FAILURE) jobs.schedule(job(false))
        }
    }
}
