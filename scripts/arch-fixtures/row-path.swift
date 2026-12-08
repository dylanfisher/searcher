// Breaks the row-path rule of scripts/arch. Never compiled.
import Browser

extension ListingViewController {
    func path(ofRow row: Int) -> String? {
        guard let listing else { return nil }
        return pane.location.folderChild(named: listing[row].name).folderPath
    }
}
