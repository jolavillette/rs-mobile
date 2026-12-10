package cc.retroshare.retroshare

/**
 * The local port of this application's core (its JSON API on 127.0.0.1).
 * The service starts the core on it and the interface asks for it through
 * the "jsonApiPort" call. Two applications built from this code must not
 * share it, or the interface of one would drive the core of the other: the
 * build type sets it in build.gradle, 9092 for a release, 9093 for a debug
 * build, which installs beside the release.
 */
object CorePort {
    const val JSON_API = BuildConfig.JSON_API_PORT
}
