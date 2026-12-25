# R8/ProGuard keep rules for the release (minified) build.
#
# Flutter ships engine keep rules automatically; this file only covers this
# app's plugins and the classes R8 can't see are reachable (JNI / reflection).

# Flutter's deferred-components code references Play Core split-install classes
# that we don't bundle — silence the warnings instead of pulling the library in.
-dontwarn com.google.android.play.core.**
-keep class io.flutter.embedding.engine.deferredcomponents.** { *; }

# pdfrx / pdfium_android — the PDF renderer loads native code and is called
# across the JNI boundary; keep it and don't warn on its optional deps.
-keep class io.github.espresso3389.** { *; }
-dontwarn io.github.espresso3389.**

# flutter_secure_storage uses AndroidX Security (EncryptedSharedPreferences),
# which pulls Tink; Tink references optional providers via reflection.
-keep class androidx.security.crypto.** { *; }
-keep class com.google.crypto.tink.** { *; }
-dontwarn com.google.crypto.tink.**

# sqlite3 native bindings used by drift.
-keep class org.sqlite.** { *; }
-dontwarn org.sqlite.**

# google_mlkit_text_recognition (full flavour only). The plugin's code names the
# recognisers for all five scripts, but only the Latin one is a dependency; R8
# stops at the four that are not there unless told that is intended.
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**

# ML Kit finds its parts (language id, translation, text recognition) by class
# name from the manifest and calls their empty constructor. Its own rules keep
# the classes, but since AGP 9 keeping a class no longer keeps its constructor.
# Without this every ML Kit call fails with a NullPointerException, and only in
# a release build: check one of those after touching any of it.
-keepclassmembers class * implements com.google.firebase.components.ComponentRegistrar {
    <init>();
}
