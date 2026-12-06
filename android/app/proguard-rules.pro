# google_mlkit_text_recognition references every ML Kit script; only Latin and
# Chinese are bundled, so R8 must not fail on the others.
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
