## 0.1.1

- Remove o bloco `sourceSets` do Kotlin DSL, que quebrava apps com
  `android.newDsl=false` (`DefaultAndroidSourceSet_Decorated cannot be cast to
  AndroidLibrarySourceSet`). `src/main/kotlin` ja e source dir padrao.
- Alinha o Kotlin do buildscript com o template do Flutter 3.50 (2.4.20).

## 0.1.0

- Initial release.
