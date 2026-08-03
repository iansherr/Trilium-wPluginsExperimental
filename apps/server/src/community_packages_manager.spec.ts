import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const managerSource = readFileSync(
    new URL("./assets/community-packages/community-packages.tsx", import.meta.url),
    "utf8"
);

describe("bundled Community Packages manager", () => {
    it("uses the supported branch move endpoint", () => {
        expect(managerSource).toMatch(
            /packageRequest\("PUT", \`branches\/\$\{sourceBranch\.branchId\}\/move-to\/\$\{targetParentBranch\.branchId\}\`\)/
        );
        expect(managerSource).not.toMatch(/packageRequest\("POST", "branches"/);
    });

    it("uses hidden-aware quick search for package-owned notes", () => {
        expect(managerSource).toMatch(/async function searchPackageNotes\(searchString\)/);
        expect(managerSource).toMatch(/quick-search\/\$\{encodeURIComponent\(searchString\)\}/);
        expect(managerSource).toMatch(/result\.searchResultNoteIds/);
        expect(managerSource).not.toMatch(/api\.searchForNote\(?s?\(/);

        for (const functionName of [
            "readSettings",
            "readInstalledPackages",
            "ensureRootNote",
            "packageNotes",
            "transactionNotes",
            "readInterruptedTransactions"
        ]) {
            const functionStart = managerSource.indexOf("async function " + functionName);
            expect(functionStart, functionName + " should exist").not.toBe(-1);
            const functionEnd = managerSource.indexOf("\\n}\\n", functionStart);
            const functionSource = managerSource.slice(functionStart, functionEnd === -1 ? undefined : functionEnd);
            expect(functionSource, functionName + " should use hidden-aware lookup").toMatch(/searchPackageNotes\(/);
        }
    });

    it("requires explicit trust before adding artifact download hosts", () => {
        expect(managerSource).toMatch(/async function confirmSourceHostTrust\(/);
        expect(managerSource).toMatch(/window\.confirm\(\[/);
        expect(managerSource).toMatch(/replaceAttribute\(settingsNote, "label", ALLOWED_SOURCE_HOSTS_LABEL, mergedHosts\)/);
        expect(managerSource).toMatch(/does not grant installed plugins runtime network access/);
    });

    it("checks every package artifact before starting an operation", () => {
        expect(managerSource).toMatch(/function requiredSourceHosts\(manifests, allowedSourceHosts\)/);
        expect(managerSource).toMatch(/confirmSourceHostTrust\(\[manifest, \.\.\.dependencyResolution\.packages\]/);
    });

    it("stores validated manifests with installed package notes for offline use", () => {
        expect(managerSource).toMatch(/const MANIFEST_LABEL = "packageManifest"/);
        expect(managerSource).toMatch(/artifactId === "manifest"/);
        expect(managerSource).toMatch(/name: MANIFEST_LABEL, value: JSON\.stringify\(manifest\)/);
        expect(managerSource).toMatch(/function parseStoredManifest\(value\)/);
        expect(managerSource).toMatch(/async function cacheInstalledManifests\(installedPackages, catalog\)/);
        expect(managerSource).toMatch(/Offline, using local plugin data/);
        expect(managerSource).toMatch(/Object\.values\(installedPackages\)[\s\S]*localCatalog/);
    });

    it("preserves an enabled package across update and surfaces the reload requirement", () => {
        expect(managerSource).toMatch(/replacePackage\(manifest, true, sourceHosts/);
        expect(managerSource).toMatch(/Its previous enabled state was preserved/);
        expect(managerSource).toMatch(/setReloadRequired\(true\)/);
        expect(managerSource).toMatch(/reloadFrontendApp/);
    });

    it("rolls back failed updates before reporting an error", () => {
        const start = managerSource.indexOf("async function replacePackage(");
        const end = managerSource.indexOf("\n}\n", start);
        const replaceSource = managerSource.slice(start, end === -1 ? undefined : end);
        expect(replaceSource).toContain("await archiveTransactionNotes(transactionId)");
        expect(replaceSource).toContain("await restorePackageNotes(previousNotes, previousEnabled)");
        expect(replaceSource).toContain("The previous package was restored.");
        expect(replaceSource).toContain("Rollback warning:");
    });

    it("archives failed installs and keeps interrupted stages recoverable", () => {
        const start = managerSource.indexOf("async function installPackageSafely(");
        const end = managerSource.indexOf("\n}\n", start);
        const installSource = managerSource.slice(start, end === -1 ? undefined : end);
        expect(installSource).toContain("await archiveTransactionNotes(transactionId)");
        expect(installSource).toContain("Partial notes were archived.");
        expect(managerSource).toMatch(/async function recoverInterruptedTransactions\(\)/);
        expect(managerSource).toMatch(/const canPromote = packageIds.length > 0 && manifests.every\(Boolean\) && currentPackages.every\(\(owned\) => owned.length === 0\)/);
        expect(managerSource).toMatch(/await archiveTransactionNotes\(transactionId\)/);
        expect(managerSource).toMatch(/Recovered \$\{promoted\} staged package operation/);
    });

    it("detects duplicate active manifests and routes them through repair", () => {
        expect(managerSource).toMatch(/manifestNoteIds: \[\]/);
        expect(managerSource).toMatch(/entry\.manifestNoteIds\.push\(note\.noteId\)/);
        expect(managerSource).toMatch(/multiple active manifests; repair to consolidate/);
        expect(managerSource).toMatch(/replacePackage\(manifest, true, sourceHosts/);
    });

    it("resolves relative artifacts from the direct manifest origin", () => {
        expect(managerSource).toMatch(/__sourceBaseUrl: new URL\("\."\, url\)\.href/);
        expect(managerSource).toMatch(/resolveSource\(manifest\.__sourceBaseUrl \|\| manifest\.repository, artifact\.source\)/);
    });

    it("keeps the catalog balanced across responsive widths", () => {
        expect(managerSource).toMatch(/className="options community-packages-shell"/);
        expect(managerSource).toMatch(/max-width: 960px/);
        expect(managerSource).toMatch(/margin: 0 auto/);
        expect(managerSource).toMatch(/className="community-packages-title-area"/);
        expect(managerSource).toMatch(/className="community-packages-back"/);
        expect(managerSource).toMatch(/text="" icon="bx-arrow-back"/);
        expect(managerSource).toMatch(/width: 40px/);
        expect(managerSource).toMatch(/height: 34px/);
        expect(managerSource).toMatch(/<h1 className="community-packages-title">Plugin Catalog<\/h1>/);
        expect(managerSource).toMatch(/title="Back to plugin settings"/);
        expect(managerSource).toMatch(/triggerCommand\("closePopupEditor"\);[\s\S]*triggerCommand\("showOptions", \{ section: "_optionsPlugins" \}\)/);
        expect(managerSource).toMatch(/className="community-packages-actions"/);
        expect(managerSource).toMatch(/text="Manage in Plugins"/);
        expect(managerSource).toMatch(/description=\{packageSummary\(manifest, entry\)\}/);
        expect(managerSource).toMatch(/function packageSummary\(manifest, entry\)/);
        expect(managerSource).toMatch(/const author = manifest\.author \|\| manifest\.maintainer/);
        expect(managerSource).not.toMatch(/<Dropdown/);
        expect(managerSource).not.toMatch(/setPinned\(entry\.id/);
        expect(managerSource).toMatch(/\.community-packages-actions \{[\s\S]*?justify-content: center;/);
        expect(managerSource).toMatch(/grid-template-columns: 1fr auto 1fr/);
        expect(managerSource).toMatch(/grid-template-rows: auto;/);
        expect(managerSource).toMatch(/margin-top: -0\.625rem/);
        expect(managerSource).toMatch(/justify-self: start;[\s\S]*align-self: start/);
        expect(managerSource).toMatch(/grid-template-columns: repeat\(2, minmax\(0, auto\)\)/);
        expect(managerSource).toMatch(/container-type: inline-size/);
        expect(managerSource).toMatch(/@container community-packages \(max-width: 700px\)/);
        expect(managerSource).toMatch(/@container community-packages \(max-width: 480px\)/);
    });
});
