import Testing
@testable import Laer

struct MaterialFileNameTests {
    @Test(arguments: [
        ("Shoreline field guide.pdf", "Shoreline field guide"),
        ("Lecture 4 slides.PPTX", "Lecture 4 slides"),
        ("Data v2.final.xlsx", "Data v2.final"),
        ("Field notes", "Field notes"),
        ("Chapter 3. Coastal change", "Chapter 3. Coastal change"),
        ("Fig. 2", "Fig. 2"),
        ("Week 3.1", "Week 3.1"),
        ("Scan.mp4", "Scan"),
        (".pdf", ".pdf"),
        ("", ""),
    ])
    func attachmentNamesShowWithoutTheirFileExtension(name: String, shown: String) {
        #expect(NewMaterialFileRow.displayName(name) == shown)
    }
}
