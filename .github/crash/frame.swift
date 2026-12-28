// How much of a frame's memory is its own, and how much CVPixelBufferGetDataSize says.
import AVFoundation
import IOSurface

func look(_ name: String, _ width: Int, _ height: Int, _ codec: AVVideoCodecType, colour: Bool) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    var settings: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height]
    if codec == .h264 { settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: 12_000_000] }
    if colour {
        settings[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
    }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    guard writer.startWriting() else { return print(name, "didn't start", writer.error as Any) }
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<3 {
        while !input.isReadyForMoreMediaData { usleep(2000) }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
        let buffer = made!
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!, start = UInt(bitPattern: base)
        let said = CVPixelBufferGetDataSize(buffer), used = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
        var left = 0, right = 0, top = 0, bottom = 0
        CVPixelBufferGetExtendedPixels(buffer, &left, &right, &top, &bottom)
        var line = "\(name) frame \(frame): says \(said), rows take \(used), around it \(left) \(right) \(top) \(bottom)"
        if let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() {
            let inside = Int(start) - Int(UInt(bitPattern: IOSurfaceGetBaseAddress(surface)))
            line += ", surface \(IOSurfaceGetAllocSize(surface)) from \(inside): PAST ITS END BY \(inside + said - IOSurfaceGetAllocSize(surface))"
        } else { line += ", no surface, malloc \(malloc_size(base))" }
        var address = vm_address_t(start), size = vm_size_t(0), info = vm_region_basic_info_data_64_t(), object = mach_port_t(0)
        var count = mach_msg_type_number_t(MemoryLayout<vm_region_basic_info_data_64_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: Int32.self, capacity: Int(count)) {
                vm_region_64(mach_task_self_, &address, &size, VM_REGION_BASIC_INFO_64, $0, &count, &object)
            }
        }
        line += ", region leaves \(Int(address) + Int(size) - Int(start))"
        print(line)
        memset(base, 128, used)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30))
    }
    writer.cancelWriting()
}
try look("h264 640x360", 640, 360, .h264, colour: false)
try look("h264 640x360 P3", 640, 360, .h264, colour: true)
try look("hevc 640x360 P3", 640, 360, .hevc, colour: true)
try look("prores 640x360 P3", 640, 360, .proRes422, colour: true)
try look("jpeg 640x360 P3", 640, 360, .jpeg, colour: true)
