import glob, json, os
for path in glob.glob(os.path.expanduser("~/Library/Logs/DiagnosticReports/*.ips")):
    report = json.loads(open(path).read().split("\n", 1)[1])
    os.remove(path)
    images = [image.get("name", "?") for image in report.get("usedImages", [])]
    crashed = report.get("faultingThread", 0)
    print("CRASHED:", json.dumps(report.get("exception", {})), json.dumps(report.get("asi", {})))
    busy = [one for one in enumerate(report.get("threads", [])) if one[0] == crashed or not any(quiet in (frame.get("symbol") or "") for frame in one[1].get("frames", [])[:1] for quiet in ("semaphore_timedwait", "__workq_kernreturn", "mach_msg2_trap"))]
    for index, thread in sorted(busy, key=lambda one: one[0] != crashed):
        print(f"Thread {index}{' (crashed)' if index == crashed else ''} {thread.get('queue') or thread.get('name') or ''}")
        for frame in thread.get("frames", [])[: 60 if index == crashed else 12]:
            print("    " + images[frame["imageIndex"]], frame.get("symbol", hex(frame.get("imageOffset", 0)))[:160], frame.get("sourceFile", ""), frame.get("sourceLine", ""))
