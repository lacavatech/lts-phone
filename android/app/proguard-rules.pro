# Linphone's native library calls back into its Java classes by name.
-keep class org.linphone.** { *; }
-dontwarn org.linphone.**
# Readable stack traces in Play's crash reports (with the mapping file Play keeps per version).
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
