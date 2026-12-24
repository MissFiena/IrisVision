allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}

subprojects {
    val fixPlugin = {
        val androidExt = extensions.findByName("android")
        if (androidExt != null && name != "app") {
            // Plugin lama tiada namespace
            try {
                val getNamespace = androidExt.javaClass.methods.find { it.name == "getNamespace" }
                val setNamespace = androidExt.javaClass.methods.find { it.name == "setNamespace" }
                if (getNamespace != null && setNamespace != null) {
                    if (getNamespace.invoke(androidExt) == null) {
                        setNamespace.invoke(androidExt, "com.irisvision.${name.replace('-', '_')}")
                    }
                }
            } catch (e: Exception) {
                println("Namespace gagal untuk $name: ${e.cause ?: e}")
            }
            // Plugin lama guna SDK lama -> error "lStar not found" masa release
            try {
                androidExt.javaClass.methods
                    .find { it.name == "setCompileSdk" }
                    ?.invoke(androidExt, 36)
            } catch (e: Exception) {
                println("compileSdk gagal untuk $name: ${e.cause ?: e}")
            }
        }
    }

    if (state.executed) {
        fixPlugin()
    } else {
        afterEvaluate {
            fixPlugin()
        }
    }
}