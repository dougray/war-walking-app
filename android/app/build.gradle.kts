import java.io.FileInputStream
import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.ksp)
}

// Release signing lives outside the repo (android/keystore.properties is
// gitignored) so it's absent for anyone who clones the repo fresh - the
// release build type falls back to unsigned in that case rather than failing.
val keystorePropertiesFile = rootProject.file("keystore.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        load(FileInputStream(keystorePropertiesFile))
    }
}

android {
    // Lint issues that existed when CI started are recorded here and
    // tolerated; any new one fails the build. Shrink the file, don't grow it.
    lint {
        baseline = file("lint-baseline.xml")
    }
    namespace = "com.warwalking.app"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.warwalking.app"
        minSdk = 26
        targetSdk = 37
        versionCode = 3
        versionName = "1.0.2"
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    // One APK per CPU type next to the universal one: IzzyOnDroid takes an APK
    // under 30 MB, and MapLibre's native library alone is ~10 MB per CPU type.
    splits {
        abi {
            isEnable = true
            reset()
            include("armeabi-v7a", "arm64-v8a", "x86", "x86_64")
            isUniversalApk = true
        }
    }
    // The dependency list AGP embeds in an APK is encrypted with a Google key, so
    // F-Droid and IzzyOnDroid can't read it and reject it. Play still gets it in
    // the App Bundle.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = true
    }

    // One APK per CPU type next to the universal one: IzzyOnDroid takes an APK
    // under 30 MB, and MapLibre's native library alone is ~10 MB per CPU type.
    splits {
        abi {
            isEnable = true
            reset()
            include("armeabi-v7a", "arm64-v8a", "x86", "x86_64")
            isUniversalApk = true
        }
    }
    // The dependency list AGP embeds in an APK is encrypted with a Google key, so
    // F-Droid and IzzyOnDroid can't read it and reject it. Play still gets it in
    // the App Bundle.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    // AGP 9's built-in Kotlin support derives the Kotlin jvmTarget from
    // compileOptions above - the old standalone `kotlinOptions {}` block
    // (from the org.jetbrains.kotlin.android plugin) no longer resolves.

    buildFeatures {
        compose = true
        buildConfig = true
    }

    testOptions {
        unitTests.all {
            // The protocol fixtures stay single-sourced in docs/protocol/fixtures
            // (shared with the iPhone app and the Pi); tests read them in place.
            it.systemProperty("warwalker.fixtures", rootProject.file("../docs/protocol/fixtures").absolutePath)
            it.inputs.dir(rootProject.file("../docs/protocol/fixtures"))
        }
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

ksp {
    arg("room.schemaLocation", "$projectDir/schemas")
}

dependencies {
    implementation(libs.core.ktx)
    implementation(libs.lifecycle.runtime.ktx)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.activity.compose)
    implementation(libs.kotlinx.coroutines.android)

    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.ui.graphics)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.compose.material3)
    implementation(libs.compose.material.icons.extended)
    debugImplementation(libs.compose.ui.tooling)

    implementation(libs.health.connect.client)

    implementation(libs.retrofit.core)
    implementation(libs.retrofit.converter.gson)
    implementation(libs.okhttp.core)
    implementation(libs.okhttp.logging.interceptor)

    implementation(libs.room.runtime)
    implementation(libs.room.ktx)
    ksp(libs.room.compiler)

    implementation(libs.security.crypto)
    implementation(libs.maplibre.android)
    implementation(libs.browser)

    testImplementation(libs.junit)
}
