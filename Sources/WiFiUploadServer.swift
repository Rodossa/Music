import Foundation
import Network
import Darwin
import SwiftUI
import UIKit

/// Встроенный мини-сервер для быстрой загрузки треков и обложек с ПК по Wi-Fi (drag-and-drop в браузере)
final class WiFiUploadServer: ObservableObject {
    @Published var isRunning = false
    @Published var serverURL: String = ""
    @Published var uploadedCount = 0
    @Published var lastStatus: String = "Ожидание подключения..."

    private let queue = DispatchQueue(label: "com.local.music.wifi-server")
    private var listener: NWListener?
    private var activeSessions: [ObjectIdentifier: HTTPConnectionSession] = [:]
    private weak var store: LibraryStore?
    private weak var player: AudioPlayer?

    func start(store: LibraryStore, player: AudioPlayer) {
        self.store = store
        self.player = player
        guard listener == nil else { return }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let port = NWEndpoint.Port(rawValue: 8080) ?? .any
            let newListener = try NWListener(using: params, on: port)

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                DispatchQueue.main.async {
                    switch state {
                    case .ready:
                        let actualPort = newListener.port?.rawValue ?? 8080
                        if let ip = Self.localWiFiIPAddress() {
                            self.serverURL = "http://\(ip):\(actualPort)"
                            self.isRunning = true
                            self.lastStatus = "Открой адрес выше в браузере на ПК"
                        } else {
                            self.serverURL = ""
                            self.isRunning = false
                            self.lastStatus = "Подключи iPhone к Wi-Fi"
                        }
                    case .failed(let error):
                        self.isRunning = false
                        self.lastStatus = "Ошибка: \(error.localizedDescription)"
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            self.listener = newListener
            newListener.start(queue: queue)
        } catch {
            DispatchQueue.main.async {
                self.isRunning = false
                self.lastStatus = "Не удалось запустить сервер"
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            guard let self = self else { return }
            let sessions = Array(self.activeSessions.values)
            self.activeSessions.removeAll()
            sessions.forEach { $0.forceCancel() }
        }
        DispatchQueue.main.async {
            self.isRunning = false
            self.serverURL = ""
            self.uploadedCount = 0
            self.lastStatus = "Остановлен"
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        let session = HTTPConnectionSession(connection: connection, server: self)
        let key = ObjectIdentifier(session)
        activeSessions[key] = session
        session.onComplete = { [weak self] in
            self?.activeSessions.removeValue(forKey: key)
        }
        session.begin()
    }

    fileprivate func dispatchRequest(
        method: String,
        path: String,
        query: [String: String],
        memoryBody: Data,
        tempFileURL: URL?,
        completion: @escaping (_ status: String, _ contentType: String, _ body: Data) -> Void
    ) {
        if method == "GET" && (path == "/" || path == "/index.html") {
            let html = Self.webPageHTML.data(using: .utf8) ?? Data()
            completion("200 OK", "text/html; charset=utf-8", html)
            return
        }

        if method == "GET" && path == "/api/state" {
            DispatchQueue.main.async { [weak self] in
                guard let store = self?.store else {
                    completion("500 Internal Server Error", "application/json", Data("{}".utf8))
                    return
                }
                let tracksPayload: [[String: Any]] = store.tracks.map { t in
                    [
                        "id": t.id.uuidString,
                        "title": t.title,
                        "collection": t.collectionName,
                        "hasCover": t.coverFileName != nil
                    ]
                }
                let payload: [String: Any] = [
                    "collections": store.collections,
                    "selectedCollection": store.selectedCollection,
                    "tracks": tracksPayload
                ]
                let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
                completion("200 OK", "application/json; charset=utf-8", data)
            }
            return
        }

        if method == "GET" && path == "/api/cover" {
            guard let idStr = query["id"], let uuid = UUID(uuidString: idStr) else {
                completion("400 Bad Request", "text/plain", Data("bad id".utf8))
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let store = self?.store,
                      let track = store.tracks.first(where: { $0.id == uuid }),
                      let data = store.coverData(for: track) else {
                    completion("404 Not Found", "text/plain", Data())
                    return
                }
                completion("200 OK", "image/jpeg", data)
            }
            return
        }

        if method == "POST" && path == "/upload" {
            guard let tempURL = tempFileURL else {
                completion("400 Bad Request", "application/json", Data("{\"ok\":false}".utf8))
                return
            }
            let fileName = query["name"] ?? "track.mp3"
            let collection = query["collection"]

            DispatchQueue.main.async { [weak self] in
                guard let self = self, let store = self.store else {
                    try? FileManager.default.removeItem(at: tempURL)
                    completion("500 Internal Server Error", "application/json", Data("{\"ok\":false}".utf8))
                    return
                }
                if let track = store.importUploadedTempFile(
                    tempURL: tempURL,
                    originalFileName: fileName,
                    collectionName: collection
                ) {
                    self.uploadedCount += 1
                    self.lastStatus = "Загружено: \(track.title)"
                    let resp: [String: Any] = [
                        "ok": true,
                        "id": track.id.uuidString,
                        "title": track.title,
                        "collection": track.collectionName
                    ]
                    let data = (try? JSONSerialization.data(withJSONObject: resp)) ?? Data("{\"ok\":true}".utf8)
                    completion("200 OK", "application/json; charset=utf-8", data)
                } else {
                    self.lastStatus = "Пропущен файл: \(fileName)"
                    completion("415 Unsupported Media Type", "application/json", Data("{\"ok\":false}".utf8))
                }
            }
            return
        }

        if method == "POST" && path == "/api/cover" {
            guard let tempURL = tempFileURL,
                  let idStr = query["id"],
                  let uuid = UUID(uuidString: idStr),
                  let imageData = try? Data(contentsOf: tempURL) else {
                if let tempURL = tempFileURL { try? FileManager.default.removeItem(at: tempURL) }
                completion("400 Bad Request", "application/json", Data("{\"ok\":false}".utf8))
                return
            }
            try? FileManager.default.removeItem(at: tempURL)

            DispatchQueue.main.async { [weak self] in
                guard let self = self, let store = self.store else {
                    completion("500 Internal Server Error", "application/json", Data("{\"ok\":false}".utf8))
                    return
                }
                if let updated = store.updateTrackCover(id: uuid, imageData: imageData) {
                    self.player?.updateMetadata(for: updated, cover: store.coverImage(for: updated))
                    self.lastStatus = "Обложка обновлена: \(updated.title)"
                    completion("200 OK", "application/json", Data("{\"ok\":true}".utf8))
                } else {
                    completion("400 Bad Request", "application/json", Data("{\"ok\":false}".utf8))
                }
            }
            return
        }

        if method == "POST" && path == "/api/rename" {
            guard let json = (try? JSONSerialization.jsonObject(with: memoryBody)) as? [String: Any],
                  let idStr = json["id"] as? String,
                  let uuid = UUID(uuidString: idStr),
                  let newTitle = json["title"] as? String else {
                completion("400 Bad Request", "application/json", Data("{\"ok\":false}".utf8))
                return
            }
            let newCollection = json["collection"] as? String

            DispatchQueue.main.async { [weak self] in
                guard let self = self, let store = self.store else {
                    completion("500 Internal Server Error", "application/json", Data("{\"ok\":false}".utf8))
                    return
                }
                if let updated = store.renameTrack(id: uuid, newTitle: newTitle, newCollection: newCollection) {
                    self.player?.updateMetadata(for: updated, cover: store.coverImage(for: updated))
                    completion("200 OK", "application/json", Data("{\"ok\":true}".utf8))
                } else {
                    completion("404 Not Found", "application/json", Data("{\"ok\":false}".utf8))
                }
            }
            return
        }

        if method == "POST" && path == "/api/collection" {
            guard let json = (try? JSONSerialization.jsonObject(with: memoryBody)) as? [String: Any],
                  let name = json["name"] as? String else {
                completion("400 Bad Request", "application/json", Data("{\"ok\":false}".utf8))
                return
            }
            DispatchQueue.main.async { [weak self] in
                self?.store?.addCollection(name)
                completion("200 OK", "application/json", Data("{\"ok\":true}".utf8))
            }
            return
        }

        if method == "POST" && path == "/api/delete" {
            guard let json = (try? JSONSerialization.jsonObject(with: memoryBody)) as? [String: Any],
                  let idStr = json["id"] as? String,
                  let uuid = UUID(uuidString: idStr) else {
                completion("400 Bad Request", "application/json", Data("{\"ok\":false}".utf8))
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let store = self.store else {
                    completion("500 Internal Server Error", "application/json", Data("{\"ok\":false}".utf8))
                    return
                }
                if self.player?.currentTrack?.id == uuid {
                    self.player?.stop()
                }
                store.deleteTrack(id: uuid)
                completion("200 OK", "application/json", Data("{\"ok\":true}".utf8))
            }
            return
        }

        if let tempURL = tempFileURL { try? FileManager.default.removeItem(at: tempURL) }
        completion("404 Not Found", "text/plain", Data("Not found".utf8))
    }

    private static func localWiFiIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name.hasPrefix("en") {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    let ip = String(cString: hostname)
                    if name == "en0" {
                        address = ip
                        break
                    } else if fallback == nil {
                        fallback = ip
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return address ?? fallback
    }

    private static let webPageHTML = """
<!DOCTYPE html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>music — загрузка треков</title>
<style>
  *{box-sizing:border-box;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif}
  body{margin:0;padding:28px 18px;background:linear-gradient(180deg,#e4e4e4,#cfcfcf);min-height:100vh;color:#1f1f1f}
  .wrap{max-width:760px;margin:0 auto}
  h1{margin:0 0 6px;font-size:26px;font-weight:600;letter-spacing:-0.5px}
  .sub{margin:0 0 20px;color:#555;font-size:14px}
  .card{background:rgba(255,255,255,0.72);backdrop-filter:blur(10px);border:1px solid rgba(0,0,0,0.08);border-radius:14px;padding:18px;margin-bottom:16px}
  .row{display:flex;gap:10px;flex-wrap:wrap;align-items:center;margin-bottom:14px}
  select,input[type=text]{padding:9px 12px;border-radius:8px;border:1px solid rgba(0,0,0,0.16);background:#fff;font-size:14px;color:#111}
  button{padding:9px 14px;border-radius:8px;border:none;background:#222;color:#f5f5f5;font-size:13px;font-weight:600;cursor:pointer}
  button.ghost{background:rgba(0,0,0,0.08);color:#222}
  button.del{background:#b83838;color:#fff;padding:7px 10px}
  .drop{border:2px dashed rgba(0,0,0,0.22);border-radius:12px;padding:34px 16px;text-align:center;cursor:pointer;transition:.15s;background:rgba(255,255,255,0.38)}
  .drop.drag{border-color:#222;background:rgba(255,255,255,0.78)}
  .prog{margin-top:12px;font-size:13px;color:#333;min-height:18px}
  .list{display:flex;flex-direction:column;gap:8px}
  .item{display:flex;align-items:center;gap:12px;padding:8px;border-radius:10px;background:rgba(255,255,255,0.65);border:1px solid rgba(0,0,0,0.06)}
  .cov{width:46px;height:46px;border-radius:6px;background:#bdbdbd;object-fit:cover;flex-shrink:0}
  .meta{flex:1;display:flex;flex-direction:column;gap:4px;min-width:0}
  .meta input{width:100%;padding:6px 8px;font-size:14px}
  .colTag{font-size:12px;color:#666}
  .acts{display:flex;gap:6px;align-items:center}
</style>
</head>
<body>
<div class="wrap">
  <h1>music</h1>
  <p class="sub">Перетащи сразу сколько угодно MP3 / M4A / FLAC / WAV — всё сразу появится на iPhone.</p>

  <div class="card">
    <div class="row">
      <label for="colSel">Коллекция:</label>
      <select id="colSel"></select>
      <input type="text" id="newCol" placeholder="Новая коллекция...">
      <button class="ghost" onclick="createCol()">Создать</button>
    </div>

    <div id="dropZone" class="drop" onclick="document.getElementById('fileIn').click()">
      <strong>Перетащи аудиофайлы сюда</strong> или нажми, чтобы выбрать с компьютера
      <input id="fileIn" type="file" multiple accept="audio/*,.mp3,.m4a,.wav,.flac,.aac,.aiff" style="display:none">
    </div>
    <div id="prog" class="prog"></div>
  </div>

  <div class="card">
    <div class="row" style="justify-content:space-between;margin-bottom:10px">
      <strong>Треки на iPhone (<span id="cnt">0</span>)</strong>
      <button class="ghost" onclick="loadState()">Обновить</button>
    </div>
    <div id="trackList" class="list"></div>
  </div>
</div>

<script>
let state = { collections: [], tracks: [] };

async function loadState() {
  const r = await fetch('/api/state');
  state = await r.json();
  const sel = document.getElementById('colSel');
  const prev = sel.value;
  sel.innerHTML = '';
  state.collections.forEach(c => {
    const opt = document.createElement('option');
    opt.value = c; opt.textContent = c;
    sel.appendChild(opt);
  });
  if (prev && state.collections.includes(prev)) sel.value = prev;

  document.getElementById('cnt').textContent = state.tracks.length;
  const list = document.getElementById('trackList');
  list.innerHTML = '';
  state.tracks.slice().reverse().forEach(t => {
    const row = document.createElement('div');
    row.className = 'item';

    const img = document.createElement('img');
    img.className = 'cov';
    if (t.hasCover) img.src = '/api/cover?id=' + encodeURIComponent(t.id) + '&t=' + Date.now();
    row.appendChild(img);

    const meta = document.createElement('div');
    meta.className = 'meta';
    const inp = document.createElement('input');
    inp.type = 'text'; inp.value = t.title;
    inp.addEventListener('keydown', e => { if (e.key === 'Enter') saveTitle(t.id, inp.value); });
    const tag = document.createElement('span');
    tag.className = 'colTag'; tag.textContent = t.collection;
    meta.appendChild(inp); meta.appendChild(tag);
    row.appendChild(meta);

    const acts = document.createElement('div');
    acts.className = 'acts';

    const saveBtn = document.createElement('button');
    saveBtn.className = 'ghost'; saveBtn.textContent = 'Имя';
    saveBtn.onclick = () => saveTitle(t.id, inp.value);
    acts.appendChild(saveBtn);

    const covBtn = document.createElement('button');
    covBtn.className = 'ghost'; covBtn.textContent = 'Обложка';
    const covIn = document.createElement('input');
    covIn.type = 'file'; covIn.accept = 'image/*'; covIn.style.display = 'none';
    covIn.onchange = async () => {
      if (!covIn.files.length) return;
      const f = covIn.files[0];
      await fetch('/api/cover?id=' + encodeURIComponent(t.id), { method: 'POST', body: f });
      loadState();
    };
    covBtn.onclick = () => covIn.click();
    acts.appendChild(covBtn); acts.appendChild(covIn);

    const delBtn = document.createElement('button');
    delBtn.className = 'del'; delBtn.textContent = '✕';
    delBtn.onclick = async () => {
      await fetch('/api/delete', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({id: t.id}) });
      loadState();
    };
    acts.appendChild(delBtn);

    row.appendChild(acts);
    list.appendChild(row);
  });
}

async function saveTitle(id, title) {
  await fetch('/api/rename', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({id, title}) });
  loadState();
}

async function createCol() {
  const inp = document.getElementById('newCol');
  const name = inp.value.trim();
  if (!name) return;
  await fetch('/api/collection', { method: 'POST', headers: {'Content-Type':'application/json'}, body: JSON.stringify({name}) });
  inp.value = '';
  await loadState();
  document.getElementById('colSel').value = name;
}

async function uploadFiles(files) {
  const prog = document.getElementById('prog');
  const col = document.getElementById('colSel').value || 'Основная';
  let done = 0, failed = 0;
  for (let i = 0; i < files.length; i++) {
    const f = files[i];
    prog.textContent = 'Загружаю ' + (i + 1) + ' из ' + files.length + ': ' + f.name;
    try {
      const url = '/upload?name=' + encodeURIComponent(f.name) + '&collection=' + encodeURIComponent(col);
      const r = await fetch(url, { method: 'POST', body: f });
      if (r.ok) done++; else failed++;
    } catch (e) { failed++; }
  }
  prog.textContent = 'Готово! Добавлено: ' + done + (failed ? ', пропущено: ' + failed : '');
  loadState();
}

const dz = document.getElementById('dropZone');
dz.addEventListener('dragover', e => { e.preventDefault(); dz.classList.add('drag'); });
dz.addEventListener('dragleave', () => dz.classList.remove('drag'));
dz.addEventListener('drop', e => {
  e.preventDefault(); dz.classList.remove('drag');
  if (e.dataTransfer.files.length) uploadFiles(e.dataTransfer.files);
});
document.getElementById('fileIn').addEventListener('change', e => {
  if (e.target.files.length) uploadFiles(e.target.files);
  e.target.value = '';
});

loadState();
</script>
</body>
</html>
"""
}

private final class HTTPConnectionSession {
    private let connection: NWConnection
    private weak var server: WiFiUploadServer?

    private var headerBuffer = Data()
    private var headersParsed = false
    private var method = "GET"
    private var path = "/"
    private var query: [String: String] = [:]
    private var contentLength = 0
    private var bytesReceived = 0

    private var streamToFile = false
    private var tempFileURL: URL?
    private var tempFileHandle: FileHandle?
    private var memoryBody = Data()
    private var finished = false
    var onComplete: (() -> Void)?

    private let maxMemoryBody = 256 * 1024
    private let headerDelimiter = Data([13, 10, 13, 10])

    init(connection: NWConnection, server: WiFiUploadServer) {
        self.connection = connection
        self.server = server
    }

    func begin() {
        receiveNext()
    }

    func forceCancel() {
        finished = true
        cleanupTemp()
        connection.cancel()
        onComplete = nil
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, !self.finished else { return }

            if let chunk = data, !chunk.isEmpty {
                if !self.headersParsed {
                    self.headerBuffer.append(chunk)
                    if self.tryParseHeaders() {
                        if self.bytesReceived >= self.contentLength {
                            self.finalizeRequest()
                            return
                        }
                    } else if self.headerBuffer.count > 32768 {
                        self.sendResponse(status: "431 Request Header Fields Too Large", contentType: "text/plain", body: Data())
                        return
                    }
                } else {
                    self.appendBodyBytes(chunk)
                    if self.bytesReceived >= self.contentLength {
                        self.finalizeRequest()
                        return
                    }
                }
            }

            if error != nil || isComplete {
                self.finalizeRequest()
                return
            }

            self.receiveNext()
        }
    }

    private func tryParseHeaders() -> Bool {
        guard let range = headerBuffer.range(of: headerDelimiter) else { return false }
        let headerData = headerBuffer.subdata(in: headerBuffer.startIndex..<range.lowerBound)
        let leftover = headerBuffer.subdata(in: range.upperBound..<headerBuffer.endIndex)
        headerBuffer.removeAll(keepingCapacity: false)

        guard let headerString = String(data: headerData, encoding: .utf8) else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain", body: Data())
            return false
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let first = lines.first else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain", body: Data())
            return false
        }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain", body: Data())
            return false
        }

        method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        if let comps = URLComponents(string: "http://localhost" + rawTarget) {
            path = comps.path
            var q: [String: String] = [:]
            if let items = comps.queryItems {
                for item in items {
                    if let val = item.value {
                        q[item.name] = val
                    }
                }
            }
            query = q
        } else {
            path = rawTarget
        }

        var expectContinue = false
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "content-length", let len = Int(value), len >= 0 {
                    contentLength = len
                } else if key == "expect", value.lowercased().contains("100-continue") {
                    expectContinue = true
                }
            }
        }

        if expectContinue {
            let cont = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
            connection.send(content: cont, completion: .contentProcessed { _ in })
        }

        if method == "POST" && (path == "/upload" || path == "/api/cover") {
            streamToFile = true
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("upload_\(UUID().uuidString).tmp")
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            tempFileURL = fileURL
            tempFileHandle = try? FileHandle(forWritingTo: fileURL)
        }

        headersParsed = true
        if !leftover.isEmpty {
            appendBodyBytes(leftover)
        }
        return true
    }

    private func appendBodyBytes(_ data: Data) {
        let remaining = max(0, contentLength - bytesReceived)
        let slice = (contentLength > 0 && data.count > remaining) ? data.prefix(remaining) : data[...]
        bytesReceived += slice.count

        if streamToFile {
            try? tempFileHandle?.write(contentsOf: Data(slice))
        } else if memoryBody.count < maxMemoryBody {
            memoryBody.append(contentsOf: slice)
        }
    }

    private func finalizeRequest() {
        guard !finished else { return }
        finished = true

        try? tempFileHandle?.close()
        tempFileHandle = nil

        guard headersParsed, let server = server else {
            cleanupTemp()
            connection.cancel()
            let done = onComplete
            onComplete = nil
            done?()
            return
        }

        let capturedTemp = tempFileURL
        tempFileURL = nil

        server.dispatchRequest(
            method: method,
            path: path,
            query: query,
            memoryBody: memoryBody,
            tempFileURL: capturedTemp
        ) { [weak self] status, contentType, body in
            self?.sendResponse(status: status, contentType: contentType, body: body)
        }
    }

    private func sendResponse(status: String, contentType: String, body: Data) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"

        var packet = Data(header.utf8)
        packet.append(body)

        connection.send(content: packet, completion: .contentProcessed { [weak self] _ in
            guard let self = self else { return }
            self.connection.cancel()
            let done = self.onComplete
            self.onComplete = nil
            done?()
        })
    }

    private func cleanupTemp() {
        try? tempFileHandle?.close()
        tempFileHandle = nil
        if let url = tempFileURL {
            try? FileManager.default.removeItem(at: url)
            tempFileURL = nil
        }
    }
}

struct WiFiUploadSheet: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var player: AudioPlayer
    @StateObject private var server = WiFiUploadServer()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Spacer(minLength: 8)

                Image(systemName: server.isRunning ? "wifi" : "wifi.exclamationmark")
                    .font(.system(size: 48, weight: .light))
                    .foregroundColor(Color(white: 0.22))

                Text("Загрузка с компьютера")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(Color(white: 0.14))

                if !server.serverURL.isEmpty {
                    VStack(spacing: 8) {
                        Text("Открой этот адрес в браузере на ПК:")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        Text(server.serverURL)
                            .font(.system(size: 22, weight: .semibold, design: .monospaced))
                            .foregroundColor(Color(white: 0.12))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(Color(white: 0.90))
                            .clipShape(RoundedRectangle(cornerRadius: 10))

                        Button("Скопировать адрес") {
                            UIPasteboard.general.string = server.serverURL
                        }
                        .font(.footnote)
                    }
                }

                Text("Перетащи сразу пачку MP3 / M4A / FLAC / WAV — там же удобно менять названия и обложки.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                VStack(spacing: 4) {
                    Text(server.lastStatus)
                        .font(.subheadline)
                        .foregroundColor(Color(white: 0.26))
                    if server.uploadedCount > 0 {
                        Text("Добавлено за сеанс: \(server.uploadedCount)")
                            .font(.caption.bold())
                            .foregroundColor(Color(white: 0.20))
                    }
                }
                .padding(.top, 4)

                Spacer()
                Text("Пока это окно открыто, экран не гаснет.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.bottom, 12)
            }
            .padding()
            .navigationTitle("По Wi-Fi")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            server.start(store: store, player: player)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            server.stop()
        }
    }
}
