import Foundation

/// Geometry shared by the scanner overlay and its resizing regression checks.
enum ScannerLayout {
    static func usableRegion(in bounds: CGRect, divisions: [CGRect]) -> CGRect {
        var regions = [bounds]
        for division in divisions where bounds.intersects(division) {
            regions = regions.flatMap { region -> [CGRect] in
                let overlap = region.intersection(division)
                guard !overlap.isNull else { return [region] }
                if overlap.height > overlap.width {
                    return [CGRect(x: region.minX, y: region.minY, width: max(0, overlap.minX - region.minX), height: region.height),
                            CGRect(x: overlap.maxX, y: region.minY, width: max(0, region.maxX - overlap.maxX), height: region.height)]
                }
                return [CGRect(x: region.minX, y: region.minY, width: region.width, height: max(0, overlap.minY - region.minY)),
                        CGRect(x: region.minX, y: overlap.maxY, width: region.width, height: max(0, region.maxY - overlap.maxY))]
            }
        }
        return regions.max { $0.width * $0.height < $1.width * $1.height } ?? bounds
    }

    static func scanArea(in bounds: CGRect, divisions: [CGRect]) -> CGRect {
        let region = usableRegion(in: bounds, divisions: divisions)
        let width = max(0, min(region.width * 0.8, 300))
        let height = max(0, min(region.height * 0.65, 160))
        return CGRect(x: region.midX - width / 2, y: region.midY - height / 2, width: width, height: height)
    }
}
