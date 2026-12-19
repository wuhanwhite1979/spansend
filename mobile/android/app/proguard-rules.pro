# JNI callbacks and dynamic binding depend on these exact Java names.
-keep class org.webrtc.** { *; }
# WebRTC M144 JNI_OnLoad also resolves JniInit and helpers by name outside org.webrtc.
-keep class org.jni_zero.** { *; }
-keep class io.flutter.embedding.engine.FlutterJNI { *; }
-keep class io.flutter.view.FlutterCallbackInformation { *; }
-keep class io.flutter.embedding.engine.dart.DartMessenger { *; }
-keepclasseswithmembernames,includedescriptorclasses class * { native <methods>; }
-keepattributes RuntimeVisibleAnnotations,AnnotationDefault,InnerClasses,EnclosingMethod
-renamesourcefileattribute SourceFile

