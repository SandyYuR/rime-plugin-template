import org.gradle.api.tasks.Delete
import org.gradle.process.ExecOperations
import javax.inject.Inject
import java.util.Properties

plugins {
    id("com.android.application")
}

val pluginVersionName = providers.gradleProperty("pluginVersionName").getOrElse("1.0.0")
val pluginVersionCode = providers.gradleProperty("pluginVersionCode").map(String::toInt).getOrElse(1)
val pluginLibrimeVersion = providers.gradleProperty("pluginLibrimeVersion").getOrElse("1.18.0")
val pluginEngine = providers.gradleProperty("pluginEngine").getOrElse("evo")
require(pluginEngine in setOf("evo", "zhongzhou")) {
    "Unsupported pluginEngine: $pluginEngine. Expected evo or zhongzhou."
}
val nativeAbi = providers.gradleProperty("pluginAbi").getOrElse("arm64-v8a")
require(nativeAbi in setOf("arm64-v8a", "x86_64")) {
    "Unsupported pluginAbi: $nativeAbi. Expected arm64-v8a or x86_64."
}
val minSdkVersion = 23

val localProperties = Properties().apply {
    val file = rootProject.file("local.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val ndkVersionName = localProperties.getProperty("rime.ndkVersion", "28.2.13676358")
val cmakeVersion = localProperties.getProperty("rime.cmakeVersion", "3.31.6")
val buildToolsVersionName = localProperties.getProperty("rime.buildToolsVersion", "36.0.0")

// Standard Android signing setup. Local builds can copy
// keystore.properties.example to keystore.properties; CI should inject the
// keystore through environment variables instead. Neither the real properties
// file nor the keystore is committed.
val keystorePropertiesFile = rootProject.file("keystore.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        keystorePropertiesFile.inputStream().use { load(it) }
    }
}
val storeFilePath = providers.environmentVariable("KEYSTORE_FILE").orNull
    ?: keystoreProperties.getProperty("storeFile")
val storePasswordValue = providers.environmentVariable("KEYSTORE_PASSWORD").orNull
    ?: keystoreProperties.getProperty("storePassword")
val keyAliasValue = providers.environmentVariable("KEY_ALIAS").orNull
    ?: keystoreProperties.getProperty("keyAlias")
val keyPasswordValue = providers.environmentVariable("KEY_PASSWORD").orNull
    ?: keystoreProperties.getProperty("keyPassword")
val storeFileResolved = storeFilePath?.takeIf { it.isNotBlank() }?.let { rootProject.file(it) }
val hasReleaseSigning = storeFileResolved?.isFile == true &&
    !storePasswordValue.isNullOrBlank() &&
    !keyAliasValue.isNullOrBlank() &&
    !keyPasswordValue.isNullOrBlank()

// Plugin-local build cache. Pass -PrimeBuildRoot=... to use another directory.
val rimeBuildRoot = providers.gradleProperty("rimeBuildRoot")
    .map { rootProject.file(it).absolutePath }
    .getOrElse(rootProject.layout.projectDirectory.dir(".cxx/rime").asFile.absolutePath)

// CI builds the engine once per engine and ABI and hands the result to the
// APK packaging step, so the APK never compiles librime a second time. Local
// builds leave this unset and compile the engine from the newest upstream
// sources.
val prebuiltEngineLibrary = providers.gradleProperty("rimePrebuiltLib").orNull
    ?.takeIf { it.isNotBlank() }
    ?.let { rootProject.file(it) }
if (prebuiltEngineLibrary != null && !prebuiltEngineLibrary.isFile) {
    throw GradleException("rimePrebuiltLib is not a file: $prebuiltEngineLibrary")
}

abstract class BuildRimeNative @Inject constructor(
    private val execOperations: ExecOperations,
) : DefaultTask() {
    @get:Internal
    abstract val sdkDirectory: DirectoryProperty

    @get:Input
    abstract val abi: Property<String>

    @get:Input
    abstract val engine: Property<String>

    @get:Input
    abstract val minSdk: Property<Int>

    @get:Input
    abstract val buildArguments: ListProperty<String>

    @get:InputFile
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val buildScript: RegularFileProperty

    @get:Optional
    @get:InputFile
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val prebuiltLibrary: RegularFileProperty

    @get:OutputDirectory
    abstract val outputDirectory: DirectoryProperty

    @TaskAction
    fun build() {
        val output = outputDirectory.get().asFile
        output.deleteRecursively()
        val abiName = abi.get()
        val prebuilt = prebuiltLibrary.orNull?.asFile
        if (prebuilt != null) {
            val target = File(output, "$abiName/librime.so")
            target.parentFile.mkdirs()
            prebuilt.copyTo(target, overwrite = true)
            return
        }
        val arguments = buildArguments.get()
        val buildRoot = arguments[2]
        execOperations.exec {
            environment("ZZE_ENGINE", engine.get())
            environment("ZZE_ABI", abiName)
            environment("ZZE_SDK", sdkDirectory.get().asFile.absolutePath)
            environment("ZZE_NDK_VERSION", arguments[0])
            environment("ZZE_CMAKE_VERSION", arguments[1])
            environment("ZZE_BUILD_ROOT", buildRoot)
            environment("ZZE_BOOST_DIR", File(buildRoot, "boost").absolutePath)
            environment("ZZE_MIN_SDK", minSdk.get().toString())
            environment("ZZE_OUTPUT", File(output, "$abiName/librime.so").absolutePath)
            commandLine("bash", buildScript.get().asFile.absolutePath)
        }
    }
}

val buildRimeNative = tasks.register<BuildRimeNative>("buildRimeNative") {
    // SDK and NDK contents are supplied by the selected toolchain installation.
    sdkDirectory.set(androidComponents.sdkComponents.sdkDirectory)
    abi.set(nativeAbi)
    engine.set(pluginEngine)
    minSdk.set(minSdkVersion)
    buildScript.set(rootProject.layout.projectDirectory.file("lib/build-engine.sh"))
    buildArguments.set(listOf(ndkVersionName, cmakeVersion, rimeBuildRoot))
    if (prebuiltEngineLibrary != null) {
        prebuiltLibrary.set(prebuiltEngineLibrary)
    }
    outputDirectory.set(layout.buildDirectory.dir("generated/rimeJniLibs"))
    inputs.files(rootProject.fileTree("lib") { exclude("**/.git") })
        .withPathSensitivity(PathSensitivity.RELATIVE)
}

android {
    namespace = "org.rime.plugin.evo"
    compileSdk = 36
    this.buildToolsVersion = buildToolsVersionName
    ndkVersion = ndkVersionName

    defaultConfig {
        applicationId = "org.rime.plugin.$pluginEngine"
        minSdk = minSdkVersion
        targetSdk = 36
        versionCode = pluginVersionCode
        ndk.abiFilters.add(nativeAbi)
        versionName = pluginVersionName
        manifestPlaceholders["librimeVersion"] = pluginLibrimeVersion
        manifestPlaceholders["pluginId"] = "librime-$pluginEngine"
    }

    // Engine-specific app name and info screen text; everything else stays in
    // src/main.
    sourceSets.getByName("main").res.directories.add("src/$pluginEngine/res")

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = storeFileResolved
                storePassword = storePasswordValue
                keyAlias = keyAliasValue
                keyPassword = keyPasswordValue
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            manifestPlaceholders["pluginChannel"] = "release"
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    packaging {
        jniLibs {
            // Extract librime.so into this plugin's nativeLibraryDir so a
            // frontend can dlopen it without copying it into its data directory.
            useLegacyPackaging = true
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

tasks.register<Delete>("rimeClean") {
    group = "rime"
    description = "Delete the plugin-local librime build cache"
    delete(rimeBuildRoot, buildRimeNative.flatMap { it.outputDirectory })
}

androidComponents {
    beforeVariants(selector().withBuildType("debug")) { it.enable = false }
    onVariants { variant ->
        variant.sources.jniLibs?.addGeneratedSourceDirectory(
            buildRimeNative,
            BuildRimeNative::outputDirectory,
        )
    }
}

base {
    archivesName.set("librime-$pluginEngine-$pluginVersionName")
}
