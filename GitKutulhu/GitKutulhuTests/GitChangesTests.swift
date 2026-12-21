import Testing

struct GitChangesTests {
    @Test func fileHeadersAreMetadataEvenWhenTheyStartWithChangeMarkers() {
        let headers = ["diff --git a/file b/file", "--- a/file", "+++ b/file"]
        let rows = GitDiffRow.split(headers.joined(separator: "\n"))

        #expect(rows.map(\.before) == headers)
        #expect(rows.map(\.after) == headers)
        #expect(rows.allSatisfy { !$0.changed && $0.oldLine == nil && $0.newLine == nil })
    }

    @Test func unequalReplacementsKeepContextAligned() {
        let rows = GitDiffRow.split("""
        @@ -5,4 +8,3 @@ function
         start
        -old one
        -old two
        +new
         end
        """).dropFirst()

        #expect(rows.map(\.before) == ["start", "old one", "old two", "end"])
        #expect(rows.map(\.after) == ["start", "new", nil, "end"])
        #expect(rows.map(\.oldLine) == [5, 6, 7, 8])
        #expect(rows.map(\.newLine) == [8, 9, nil, 10])
        #expect(rows.map(\.changed) == [false, true, true, false])
    }

    @Test func consecutiveHunksFlushPendingChangesAndResetLineNumbers() {
        let rows = GitDiffRow.split("""
        @@ -2 +1,0 @@
        -removed
        @@ -21,0 +21,2 @@
        +first
        +second
        """)

        #expect(rows.map(\.oldLine) == [nil, 2, nil, nil, nil])
        #expect(rows.map(\.newLine) == [nil, nil, nil, 21, 22])
        #expect(rows.filter(\.changed).map(\.before) == ["removed", nil, nil])
        #expect(rows.filter(\.changed).map(\.after) == [nil, "first", "second"])
    }

    @Test func preservesBlankLinesIndentationAndLiteralChangeMarkers() {
        let rows = GitDiffRow.split("@@ -0,0 +1,3 @@\n+\n+\tRésumé\n+++count").dropFirst()

        #expect(rows.map(\.before) == [nil, nil, nil])
        #expect(rows.map(\.after) == ["", "\tRésumé", "++count"])
        #expect(rows.map(\.newLine) == [1, 2, 3])
    }

    @Test func missingNewlineMarkerDoesNotConsumeALine() {
        let marker = #"\ No newline at end of file"#
        let rows = GitDiffRow.split("@@ -1 +1 @@\n-old\n\(marker)\n+new").dropFirst()

        #expect(rows.map(\.before) == ["old", marker, nil])
        #expect(rows.map(\.after) == [nil, marker, "new"])
        #expect(rows.map(\.changed) == [true, false, true])
        #expect(rows.map(\.oldLine) == [1, nil, nil])
        #expect(rows.map(\.newLine) == [nil, nil, 1])
    }

    @Test func selectionIdentityDistinguishesIndexFromWorktreeAndSurvivesStatusChanges() {
        let path = "docs/é\t[notes]*\n.txt"
        let staged = GitWorkingFile(path: path, staged: true, status: "A", conflicted: false)
        let edited = GitWorkingFile(path: path, staged: false, status: "M", conflicted: false)
        let deleted = GitWorkingFile(path: path, staged: false, status: "D", conflicted: false)

        #expect(staged.id != edited.id)
        #expect(edited.id == deleted.id)
    }
}
