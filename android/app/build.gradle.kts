plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// CI passes the build number; it becomes versionCode and the release tag (v1.0.N),
// which is how the in-app updater knows a newer version exists.
val buildNumber = (System.getenv("KAVACH_BUILD") ?: "1").toInt()

android {
    namespace = "app.kavach.vpn"
    compileSdk = 35

    defaultConfig {
        applicationId = "app.kavach.vpn"
        minSdk = 24
        targetSdk = 35
        versionCode = buildNumber
        versionName = "1.0.$buildNumber"
        buildConfigField("String", "UPDATE_REPO", "\"Sumit607/kavach\"")
    }

    signingConfigs {
        create("release") {
            val ks = System.getenv("KAVACH_KEYSTORE")
            if (ks != null) {
                storeFile = file(ks)
                storePassword = System.getenv("KAVACH_KEYSTORE_PASSWORD")
                keyAlias = "kavach"
                keyPassword = System.getenv("KAVACH_KEYSTORE_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("release")
        }
    }

    buildFeatures { buildConfig = true }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("com.wireguard.android:tunnel:1.0.20250531")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("com.google.android.material:material:1.12.0")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.3")
}
