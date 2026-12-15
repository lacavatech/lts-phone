plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("com.google.gms.google-services")
}

android {
    namespace = "com.lacavatech.softphone"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }

    defaultConfig {
        applicationId = "com.lacavatech.softphone"
        minSdk = 29
        targetSdk = 36
        // scripts/release.sh raises versionCode for every upload.
        versionCode = 2
        versionName = "1.0"
        // Firebase project number: the gateway matches it to its service account (pn-param).
        buildConfigField("String", "FIREBASE_PROJECT_NUMBER", "\"976823922071\"")
    }
    // Play upload key: outside the repo, password from the Keychain (scripts/release.sh). Play re-signs with
    // the app signing key it holds. Without these variables a release build is not signed.
    signingConfigs {
        create("upload") {
            val store = System.getenv("LTS_UPLOAD_STORE")
            if (store != null) {
                storeFile = file(store)
                storePassword = System.getenv("LTS_UPLOAD_PASSWORD")
                keyAlias = "upload"
                keyPassword = System.getenv("LTS_UPLOAD_PASSWORD")
            }
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (System.getenv("LTS_UPLOAD_STORE") != null) signingConfig = signingConfigs.getByName("upload")
        }
        // The release build signed with the debug key: installs over a debug build, so test phones keep their accounts.
        create("staging") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += "release"
        }
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    packaging {
        jniLibs.useLegacyPackaging = true
    }
}

dependencies {
    implementation("org.linphone:linphone-sdk-android:5.5.47")
    implementation(platform("com.google.firebase:firebase-bom:35.3.0"))
    implementation("com.google.firebase:firebase-messaging")
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.core:core-ktx:1.19.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.11.1")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.camera:camera-camera2:1.7.0")
    implementation("androidx.camera:camera-lifecycle:1.7.0")
    implementation("androidx.camera:camera-view:1.7.0")
    implementation("com.google.zxing:core:3.5.4")
    // Play services (via Firebase) pulls in Fragment 1.1, too old for the Activity Result API.
    implementation("androidx.fragment:fragment:1.9.1")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20261213")
}
