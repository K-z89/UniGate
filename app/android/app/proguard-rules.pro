# UniGate release keep rules.
#
# Minification is currently disabled in build.gradle.kts (the gomobile
# AAR + Flutter engine make R8 gains marginal and breakage hard to
# diagnose on-device). These rules are wired in so enabling
# isMinifyEnabled later does not silently break the VPN: the Go core
# reaches Java through JNI reflection (gomobile bind), the socket
# protector is a Java interface implemented in Kotlin and invoked
# from Go, and the VpnService/MainActivity are referenced from the
# manifest and PendingIntents.
-keep class com.unigate.** { *; }
-keep class go.** { *; }
-keep class io.flutter.** { *; }
-keepattributes Signature,InnerClasses,EnclosingMethod
-dontwarn go.**
-dontwarn com.unigate.**
