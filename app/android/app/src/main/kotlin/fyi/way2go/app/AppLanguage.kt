package fyi.way2go.app

import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import java.util.Locale

/**
 * The language of Way2Go, which the user picks inside the app (`lib/src/l10n.dart`).
 *
 * From Android 13 the system has a language setting for each app as well. The two are kept the
 * same: [set] passes the choice on, and Dart asks for [chosen] when the app starts and whenever
 * it comes back. On older versions Android knows nothing of it, so the few texts that Android
 * shows for Way2Go are looked up through [localized] on every version.
 */
internal object AppLanguage {
    /** What Dart calls following the system. */
    private const val SYSTEM = "system"
    private val LANGUAGES = setOf("en", "ms", "zh")

    /** The language Way2Go shows, once Dart has said so. */
    @Volatile
    private var shown: String? = null

    /** The language chosen in Android's settings, or "system"; null before Android 13. */
    fun chosen(context: Context): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        val locales = context.getSystemService(LocaleManager::class.java)?.applicationLocales
            ?: return null
        return if (locales.isEmpty) SYSTEM else locales[0].language
    }

    /** Takes over the setting [choice], and the language [language] that Way2Go shows for it. */
    fun set(context: Context, choice: String?, language: String?) {
        if (language in LANGUAGES) shown = language
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (choice != SYSTEM && choice !in LANGUAGES) return
        if (choice == chosen(context)) return
        context.getSystemService(LocaleManager::class.java)?.applicationLocales =
            if (choice == null || choice == SYSTEM) {
                LocaleList.getEmptyLocaleList()
            } else {
                LocaleList.forLanguageTags(tag(choice))
            }
    }

    /** The full name of a language: Way2Go's Chinese is in simplified characters. */
    private fun tag(language: String) = if (language == "zh") "zh-Hans" else language

    /** [context], with resources in the language Way2Go shows. */
    fun localized(context: Context): Context {
        val language = shown ?: return context
        val configuration = Configuration(context.resources.configuration)
        configuration.setLocale(Locale.forLanguageTag(tag(language)))
        return context.createConfigurationContext(configuration)
    }
}
