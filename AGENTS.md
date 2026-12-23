# Apple frontend release checklist

For internal TestFlight, use the local Mac when available; use Xcode Cloud only
as fallback. Keep the Apple frontend on main and sync the exact release source
after packaging. Do not modify or publish the backend.

A build is **not released** merely because an upload succeeded. For every
TestFlight release (including automated feedback fixes):

1. Review encrypted dependencies and the intended distribution territories.
   The current Apple questionnaire has been completed with standard encryption
   and no France distribution, which Apple accepted without requesting
   documentation. AppInfo.plist declares the corresponding exemption from
   Apple export documentation via ITSAppUsesNonExemptEncryption = false.
   This does not mean there is no encryption. Re-evaluate on any crypto or
   territory change; never invent a compliance code or claim an exemption
   without a verified determination. See Apple's [export compliance overview](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/)
   and [Info.plist key reference](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption).
2. Verify the exact signed IPA build number and exported Info.plist (not only the
   source plist), including the export declaration. Verify code signing and all
   required capabilities. Run the appropriate client and simulator checks.
3. Upload to the intended internal testing channel. Confirm upload success,
   but report it only as uploaded/processing.
4. Open App Store Connect after processing; inspect the exact build. If
   Missing Export Compliance appears, complete the verified questionnaire
   before considering distribution successful. Do not wait for an email as a
   substitute for inspecting a missing-compliance status.
5. Verify the exact build is **Testing** in the intended internal tester group
   or that Apple confirms it is available to the tester. Do not automatically
   distribute to external groups or the App Store.
6. Keep a follow-up check until that state is confirmed. If account sign-in
   is required, surface that blocker promptly rather than repeatedly reporting
   processing or silently leaving compliance unfinished.
