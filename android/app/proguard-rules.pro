# flutter_local_notifications 用 Gson 儲存排程，泛型資訊不能被移除，
# 否則正式版會在讀取排程時閃退。
-keepattributes Signature
-keepattributes *Annotation*
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
-keep class com.dexterous.** { *; }
