// Turns the still and the clip in UITests/Media into a real Live Photo pair.
// Usage: swift UITests/MakeLivePhoto.swift <output folder>
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let media = URL(fileURLWithPath: "UITests/Media")
let id = UUID().uuidString
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

// The still carries the identifier in Apple's maker note.
let still = CGImageSourceCreateWithURL(media.appendingPathComponent("IMG_0100.JPG") as CFURL, nil)!
let photo = CGImageDestinationCreateWithURL(
    output.appendingPathComponent("IMG_0100.JPG") as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(photo, CGImageSourceCreateImageAtIndex(still, 0, nil)!, [
    kCGImagePropertyMakerAppleDictionary: ["17": id],
    kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2025:09:15 16:20:00"],
] as CFDictionary)
precondition(CGImageDestinationFinalize(photo))

// The clip carries the same identifier, and a timed marker for the moment of the still.
func item(_ key: String, _ value: NSObject & NSCopying, _ type: String) -> AVMetadataItem {
    let item = AVMutableMetadataItem()
    item.keySpace = .quickTimeMetadata
    item.key = key as NSString
    item.value = value
    item.dataType = type
    return item
}
let text = kCMMetadataBaseDataType_UTF8 as String
let byte = kCMMetadataBaseDataType_SInt8 as String
let stillTime = "com.apple.quicktime.still-image-time"

let clip = AVURLAsset(url: media.appendingPathComponent("IMG_0100.MOV"))
let track = try await clip.loadTracks(withMediaType: .video)[0]
let format = try await track.load(.formatDescriptions)[0]
let reader = try AVAssetReader(asset: clip)
let frames = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
reader.add(frames)

let writer = try AVAssetWriter(outputURL: output.appendingPathComponent("IMG_0100.MOV"), fileType: .mov)
writer.metadata = [
    item("com.apple.quicktime.content.identifier", id as NSString, text),
    item("com.apple.quicktime.creationdate", "2025-09-15T16:20:00+0000" as NSString, text),
]
let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
writer.add(video)
var description: CMFormatDescription?
CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
    allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
    metadataSpecifications: [[
        kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/" + stillTime,
        kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: byte,
    ]] as CFArray, formatDescriptionOut: &description)
let marker = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
let markers = AVAssetWriterInputMetadataAdaptor(assetWriterInput: marker)
writer.add(marker)

precondition(reader.startReading() && writer.startWriting())
writer.startSession(atSourceTime: .zero)
markers.append(AVTimedMetadataGroup(
    items: [item(stillTime, 0 as NSNumber, byte)],
    timeRange: CMTimeRange(start: CMTime(value: 1, timescale: 1), duration: CMTime(value: 1, timescale: 30))))
marker.markAsFinished()
while let frame = frames.copyNextSampleBuffer() {
    while !video.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
    precondition(video.append(frame), "\(String(describing: writer.error))")
}
video.markAsFinished()
await writer.finishWriting()
precondition(writer.status == .completed, "\(String(describing: writer.error))")
print("Made Live Photo", id)
