import Foundation

func fixtureReviewsDirectory() -> URL? {
#if FIXTURE_RUNTIME
    return FixtureContext.shared?.fixtureRoot.appending(path: "reviews")
#else
    return nil
#endif
}

/// File seam for stores that write their own file in Application Support. The fixture binary
/// (`FIXTURE_RUNTIME`) redirects it under the fixture root, so fixture runs never read or
/// overwrite the developer's files.
func fixtureAwareSupportFileURL(_ fileName: String) -> URL {
#if FIXTURE_RUNTIME
    if let ctx = FixtureContext.shared, ctx.isActive {
        return ctx.fixtureRoot.appending(path: "store").appending(path: "Verdi").appending(path: fileName)
    }
#endif
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: AppIdentity.storageDirectory(for: "Verdi")).appending(path: fileName)
}

/// Storage seam: the fixture binary (`FIXTURE_RUNTIME`) redirects stores under the
/// fixture root, otherwise the real Application Support storage. Production compiles
/// only the real path.
func fixtureAwareStorage(subdirectory: String, filename: String) -> StorageProvider {
#if FIXTURE_RUNTIME
    if FixtureContext.shared?.isActive == true {
        return FixtureStorageProvider(
            subdirectory: subdirectory,
            filename: filename
        )
    }
#endif
    return ApplicationSupportStorage(
        subdirectory: subdirectory,
        filename: filename
    )
}
