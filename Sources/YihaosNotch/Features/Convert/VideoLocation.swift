import AVFoundation

/// Where a video or a recording was made. Files say it for the whole, for single tracks, and
/// some cameras all along in a track of its own.
enum VideoLocation {
    /// "location.ISO6709", "location.accuracy…", "©xyz" in QuickTime files, "loci" in MP4 ones.
    static func isLocation(_ identifier: String) -> Bool {
        let identifier = identifier.lowercased()
        return identifier.contains("location") || identifier.contains("xyz") || identifier.hasSuffix("/loci")
    }

    static func isLocation(_ item: AVMetadataItem) -> Bool {
        item.identifier.map { isLocation($0.rawValue) } == true || item.commonKey == .commonKeyLocation
    }

    /// `asset` as it is but for where it was made, and the metadata to export it with if that has
    /// to be said apart. Only what the file says about itself is read, and nothing is copied: a
    /// file that doesn't say where is given back untouched.
    @concurrent
    static func removed(from asset: AVURLAsset) async throws -> (asset: AVAsset, metadata: [AVMetadataItem]?) {
        let metadata = try await asset.load(.metadata), tracks = try await asset.load(.tracks)
        var logs: Set<CMPersistentTrackID> = [], tagged: Set<CMPersistentTrackID> = []
        for track in tracks {
            if track.mediaType == .metadata, try await track.load(.formatDescriptions).contains(where: mayLocate) {
                logs.insert(track.trackID)
            } else if try await track.load(.metadata).contains(where: isLocation) {
                tagged.insert(track.trackID)
            }
        }
        let isSaid = metadata.contains(where: isLocation), inTracks = !logs.isEmpty || !tagged.isEmpty
        guard isSaid || inTracks else { return (asset, nil) }
        // Changed in memory only, never written: the file stays as it is.
        let movie = AVMutableMovie(url: asset.url, options: nil)
        guard movie.tracks.count == tracks.count else {
            // Not a QuickTime or MP4 file: those say it only for the whole.
            if inTracks { throw CocoaError(.fileReadUnknown) }
            return (asset, metadata.filter { !isLocation($0) })
        }
        if isSaid { movie.metadata = movie.metadata.filter { !isLocation($0) } }
        for track in movie.tracks {
            if logs.contains(track.trackID) {
                movie.removeTrack(track)
            } else if tagged.contains(track.trackID) {
                track.metadata = track.metadata.filter { !isLocation($0) }
            }
        }
        return (movie, nil)
    }

    /// Whether what's noted all along may be where the camera was. A log in a maker's own format
    /// (an action camera's or a drone's, which have it) can't be looked into, and nothing else
    /// can read it either.
    private static func mayLocate(_ format: CMFormatDescription) -> Bool {
        guard format.mediaSubType == .init(rawValue: kCMMetadataFormatType_Boxed) else { return true }
        let kinds = CMMetadataFormatDescriptionGetIdentifiers(format) as? [String] ?? []
        return kinds.contains(where: isLocation)
    }
}
