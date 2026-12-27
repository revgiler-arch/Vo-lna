# Оптимизация (R8) включена ради скорости интерфейса. Имена не меняем — так отчёты об ошибках читаемы.
-dontobfuscate

# NewPipeExtractor и движок JavaScript Rhino (расшифровка ссылок YouTube) — держим целиком:
# они местами работают через рефлексию.
-keep class org.schabi.newpipe.extractor.** { *; }
-keep class org.mozilla.javascript.** { *; }
-keep class org.mozilla.classfile.** { *; }
-keep class javax.script.** { *; }
-dontwarn org.mozilla.javascript.**
-dontwarn javax.script.**
-dontwarn jdk.dynalink.**
-dontwarn java.beans.**

# Protobuf (используется извлекателем YouTube)
-keepclassmembers class * extends com.google.protobuf.GeneratedMessageLite { <fields>; }
-dontwarn com.google.protobuf.**

# Разбор HTML/JSON в извлекателе
-keep class org.jsoup.** { *; }
-dontwarn org.jsoup.**
-keep class com.grack.nanojson.** { *; }
-dontwarn com.grack.nanojson.**

# OkHttp / Okio
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**

# kotlinx.serialization (если подтянется зависимостями)
-keepclassmembers class kotlinx.serialization.json.** { *** Companion; }
-dontwarn kotlinx.serialization.**

-keepclassmembers class * implements java.io.Serializable {
    static final long serialVersionUID;
    !static !transient <fields>;
    private void writeObject(java.io.ObjectOutputStream);
    private void readObject(java.io.ObjectInputStream);
}
