# Keep local JNI AI plugins (llama.cpp, stable-diffusion.cpp, LiteRT-LM, Dart JNI)
-keep class com.write4me.llama_flutter_android.** { *; }
-keepclassmembers class com.write4me.llama_flutter_android.** { *; }
-keep class com.example.sd_flutter_android.** { *; }
-keepclassmembers class com.example.sd_flutter_android.** { *; }
-keep class com.google.ai.edge.litertlm.** { *; }
-keepclassmembers class com.google.ai.edge.litertlm.** { *; }
-keep class com.songhieu.flutter_litert_lm.** { *; }
-keepclassmembers class com.songhieu.flutter_litert_lm.** { *; }
-keep class com.github.dart_lang.jni.** { *; }
-keep class com.orailnoor.privatelm.** { *; }

# Keep Kotlin FunctionN.invoke(...) callbacks invoked from C++ JNI via GetMethodID("invoke", ...)
-keep interface kotlin.jvm.functions.Function* { *; }
-keepclassmembers class * implements kotlin.jvm.functions.Function0 {
    public java.lang.Object invoke();
}
-keepclassmembers class * implements kotlin.jvm.functions.Function1 {
    public java.lang.Object invoke(java.lang.Object);
}
-keepclassmembers class * implements kotlin.jvm.functions.Function2 {
    public java.lang.Object invoke(java.lang.Object, java.lang.Object);
}

# Keep Stable Diffusion JNI progress callbacks invoked via GetMethodID("onProgress", "(II)V")
-keepclassmembers class * {
    public void onProgress(int, int);
}

# Keep native methods across all classes
-keepclasseswithmembernames,includedescriptorclasses class * {
    native <methods>;
}

# Keep line numbers for stack traces and Play Console deobfuscation
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

-dontwarn com.google.android.play.core.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**
-dontwarn org.codehaus.mojo.animal_sniffer.**
