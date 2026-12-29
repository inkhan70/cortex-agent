# Keep the llama.cpp bridge JNI entry points reachable after shrinking.
-keep class com.clusterlab.cortex_ai_agent** { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}
# The native libraries are loaded by name at runtime.
-keep class ** { native <methods>; }
