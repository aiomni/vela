# Installed app launch regression

## Failure

Four launches of Vela 0.0.16 (2026121301) failed while initializing the localized
lid service status. SwiftPM's generated resource accessor checked the app root
and the original build directory. The signed bundle carried the catalog under
`Contents/Resources`. Once the temporary build directory disappeared, the
accessor trapped before the menu bar item appeared.

## Fix

App executables now resolve their resource bundles under their own
`Contents/Resources`. Only unbundled tools and package tests evaluate the
generated accessor. Signed packaging exercises both executables and fails if
the catalog, companion data, icons, shader sources or web client cannot load.

## Verification

- Swift ran 171 XCTest cases with one optional synthetic browser transport test
  skipped and zero failures. All nine Swift Testing cases and 11 release tests
  passed. The localization and companion asset checks passed.
- With the release build directory moved away, both signed executables passed
  the resource checks using the original temporary path and its canonical path.
  Vela passed the settings control checks in both languages. Vela Connect
  passed all 22 viewport checks.
- The mounted DMG and extracted ZIP passed the resource checks, signature and
  update validation. Both apps retained their previous signing certificate
  and designated requirement. Both archives passed checksum verification.
- The installed arm64 app 0.0.16 (2026121302) completed launch from
  `/Applications/Vela.app` with the settings window visible. The same process
  was running over a minute later with no new crash report.
