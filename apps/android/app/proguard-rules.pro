# Preserve source file and line numbers for readable crash stack traces.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# kotlinx.serialization runtime & generated serializer lookups
-keepattributes *Annotation*, InnerClasses
-dontnote kotlinx.serialization.AnnotationsKt
-keepclassmembers class kotlinx.serialization.json.** {
    *** Companion;
}
-keepclasseswithmembers class kotlinx.serialization.json.** {
    kotlinx.serialization.KSerializer serializer(...);
}
-keep,includedescriptorclasses class fun.yunle.apps.**$$serializer { *; }
-keepclassmembers class fun.yunle.apps.** {
    *** Companion;
}
-keepclasseswithmembers class fun.yunle.apps.** {
    kotlinx.serialization.KSerializer serializer(...);
}

# Auth SDK (OIDC / WeChat callbacks)
-keep class fun.yunle.auth.** { *; }

# AndroidSVG reflection paths
-keep class com.caverock.androidsvg.** { *; }
