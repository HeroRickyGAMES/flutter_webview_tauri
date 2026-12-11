group = "dev.tauriwebview.android"
version = "1.0-SNAPSHOT"

buildscript {
    // Alinhado com o template do Flutter 3.50 (AGP 9.3.1 + Kotlin 2.4.20).
    // O Flutter aplica o KGP neste modulo quando o app define
    // android.builtInKotlin=false (migrator de apps que ainda aplicam
    // kotlin-android), entao o plugin nao deve declarar o KGP em `plugins {}`.
    val kotlinVersion = "2.4.20"
    repositories {
        google()
        mavenCentral()
    }

    dependencies {
        classpath("com.android.tools.build:gradle:9.3.1")
        classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:$kotlinVersion")
    }
}

allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    id("com.android.library")
}

android {
    namespace = "dev.tauriwebview.android"

    compileSdk = 36

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // Sem `sourceSets` customizado: `src/main/kotlin` ja e source dir padrao
    // do KGP/Kotlin embutido. Declarar `sourceSets` no Kotlin DSL quebrava
    // apps com android.newDsl=false:
    // "DefaultAndroidSourceSet_Decorated cannot be cast to
    // AndroidLibrarySourceSet".

    defaultConfig {
        minSdk = 24
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}
