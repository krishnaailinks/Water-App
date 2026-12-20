# The Flutter embedding references Google Play Feature Delivery classes from
# FlutterPlayStoreSplitApplication and PlayStoreDeferredComponentManager even
# when an app does not use deferred components. This app does not, and the
# Play Core library is not a dependency, so R8 finds the references unresolved
# and fails the release build. These classes are never loaded at runtime.
-dontwarn com.google.android.play.core.**

# ML Kit discovers these components by manifest name and invokes their
# default constructors reflectively. The library rule only kept the classes.
-keep class * implements com.google.firebase.components.ComponentRegistrar {
    public <init>();
}
