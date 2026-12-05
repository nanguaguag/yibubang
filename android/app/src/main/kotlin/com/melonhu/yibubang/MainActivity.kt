package com.melonhu.yibubang

import android.graphics.Color
import android.os.Bundle
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yibubang/bank_validation")
            .setMethodCallHandler { call, result ->
                if (call.method == "validate") {
                    val path = call.argument<String>("path")
                    if (path == null) result.error("invalid_path", "缺少题库路径", null)
                    else BankValidator.validate(path, call.argument<String>("bankId"), result)
                } else result.notImplemented()
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 沉浸式：让内容延伸到系统栏之后，并让状态栏/导航栏（小白条）背景透明
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
    }
}
