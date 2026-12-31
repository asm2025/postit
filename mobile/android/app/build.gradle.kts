import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keyProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val vaultDir: File? = keyProperties.getProperty("vaultDir")?.let { rootProject.file(it) }

// The signing secrets of one environment, or null when the vault is not extracted.
fun vaultSigning(env: String): Properties? {
    val dir = vaultDir ?: return null
    val file = File(dir, "$env/android.env")
    if (!file.exists() || !File(dir, "$env/android.jks").exists()) return null
    return Properties().apply { file.inputStream().use { load(it) } }
}

android {
    namespace = "io.github.asm2025.postit"
    compileSdk = maxOf(37, flutter.compileSdkVersion)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.asm2025.postit"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 29
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        for (env in listOf("qa", "production")) {
            val secrets = vaultSigning(env) ?: continue
            create(env) {
                storeFile = File(vaultDir, "$env/android.jks")
                storePassword = secrets.getProperty("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = secrets.getProperty("ANDROID_KEY_ALIAS")
                keyPassword = secrets.getProperty("ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildFeatures {
        resValues = true
    }

    flavorDimensions += "env"
    productFlavors {
        create("development") {
            dimension = "env"
            applicationIdSuffix = ".dev"
            resValue("string", "app_name", "postit dev")
            manifestPlaceholders["appAuthRedirectScheme"] = "postit-dev"
            signingConfig = signingConfigs.getByName("debug")
        }
        create("qa") {
            dimension = "env"
            applicationIdSuffix = ".qa"
            resValue("string", "app_name", "postit qa")
            manifestPlaceholders["appAuthRedirectScheme"] = "postit-qa"
            // Without the keystore the flavor falls back to debug signing so Gradle configures;
            // the release tasks themselves refuse to run (see below).
            signingConfig = signingConfigs.findByName("qa") ?: signingConfigs.getByName("debug")
        }
        create("production") {
            dimension = "env"
            resValue("string", "app_name", "postit")
            manifestPlaceholders["appAuthRedirectScheme"] = "postit"
            signingConfig = signingConfigs.findByName("production") ?: signingConfigs.getByName("debug")
        }
    }
    buildTypes {
        release {
            // Signing comes from the product flavor (see productFlavors); debug builds keep debug signing.
        }
    }
}

// A qa or production release signed with the debug key could be installed over by anyone,
// so building one without its keystore is an error. -Ppostit.allowDebugSigning=true allows it
// for a local test build that is never distributed.
val releaseTask = Regex("^(assemble|bundle|package)(Qa|Production)Release$")
tasks.configureEach {
    val match = releaseTask.find(name) ?: return@configureEach
    val env = match.groupValues[2].lowercase()
    doFirst {
        if (android.signingConfigs.findByName(env) == null && findProperty("postit.allowDebugSigning") != "true") {
            throw GradleException(
                "postit: no $env keystore. Set vaultDir in mobile/android/key.properties and extract " +
                    "!ref/vault/$env/android.jks and android.env, or pass -Ppostit.allowDebugSigning=true " +
                    "for a local test build that is never distributed.",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

// UnifiedPush's Android connector depends on the Java Tink artifact while flutter_secure_storage
// depends on tink-android; both ship the same classes. Resolve to the Android build only.
configurations.configureEach {
    resolutionStrategy.dependencySubstitution {
        substitute(module("com.google.crypto.tink:tink"))
            .using(module("com.google.crypto.tink:tink-android:1.24.0"))
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}

// The development flavor trusts the dev CA in debug builds. The CA file is generated by
// cert.ps1 / cert.sh and git-ignored, so it is copied in at build time, twice:
// - as res/raw/postit_dev_ca.crt for network_security_config (native code: AppAuth);
// - as the Flutter asset assets/dev/postit-dev-ca.crt for dio, because Dart's HttpClient
//   ignores network_security_config.
val devCa = rootProject.file("../../docker/shared/nginx/certs/postit-dev-ca.crt")
val devCaAsset = rootProject.file("../assets/dev/postit-dev-ca.crt")

abstract class CopyDevCa : DefaultTask() {
    // InputFiles, not InputFile: a missing CA reaches the task action and its message.
    @get:InputFiles
    abstract val source: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val resDir: DirectoryProperty

    @get:OutputFile
    abstract val assetFile: RegularFileProperty

    @TaskAction
    fun copy() {
        val ca = source.singleFile
        if (!ca.isFile) {
            throw GradleException(
                "Missing ${ca.path}. Run ./cert.ps1 (or ./cert.sh) from the repo root to create the dev certificate.",
            )
        }
        val raw = resDir.get().dir("raw").asFile.apply { mkdirs() }
        ca.copyTo(File(raw, "postit_dev_ca.crt"), overwrite = true)
        ca.copyTo(assetFile.get().asFile, overwrite = true)
    }
}

androidComponents {
    onVariants(selector().withFlavor("env" to "development")) { variant ->
        val copy = tasks.register<CopyDevCa>("copy${variant.name.replaceFirstChar(Char::uppercase)}DevCa") {
            source.from(devCa)
            assetFile.set(devCaAsset)
        }
        variant.sources.res?.addGeneratedSourceDirectory(copy, CopyDevCa::resDir)
        // Flutter bundles assets in compileFlutterBuild<Variant>; the asset must exist first.
        val flutterTask = "compileFlutterBuild${variant.name.replaceFirstChar(Char::uppercase)}"
        tasks.matching { it.name == flutterTask }.configureEach { dependsOn(copy) }
    }
}
