import java.util.Properties

plugins {
    id("com.android.application")
}

// Release signing: set SIGNING_KEYSTORE, SIGNING_KEY_ALIAS, SIGNING_STORE_PASSWORD,
// SIGNING_KEY_PASSWORD in the environment (or companion/signing.properties) to
// produce a signed release APK; without them the release build stays unsigned
// so local packaging fails loudly instead of shipping silently-unsigned bits.
val keystoreProperties = Properties().apply {
    val env = System.getenv("SIGNING_KEYSTORE")
    if (env != null) {
        put("storeFile", env)
        System.getenv("SIGNING_KEY_ALIAS")?.let { put("keyAlias", it) }
        System.getenv("SIGNING_STORE_PASSWORD")?.let { put("storePassword", it) }
        System.getenv("SIGNING_KEY_PASSWORD")?.let { put("keyPassword", it) }
    } else {
        val propsFile = rootProject.file("signing.properties")
        if (propsFile.exists()) {
            propsFile.inputStream().use { load(it) }
        }
    }
}

android {
    namespace = "com.androidex.companion"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.androidex.companion"
        minSdk = 26
        targetSdk = 37
        versionCode = 4
        versionName = "1.3"
    }

    signingConfigs {
        if (keystoreProperties.containsKey("storeFile")) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword", keystoreProperties.getProperty("storePassword"))
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            if (keystoreProperties.containsKey("storeFile")) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        buildConfig = true
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.20.0")
    implementation("androidx.appcompat:appcompat:1.8.0")
    implementation("com.squareup.okhttp3:okhttp:5.5.1")

    testImplementation("junit:junit:4.13.2")
    // Real org.json implementation: android.jar only ships stubs, which throw
    // "not mocked" in JVM unit tests. This shadows the stub on the test classpath.
    testImplementation("org.json:json:20240303")
}
