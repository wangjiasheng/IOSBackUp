import XCTest
@testable import PhonoSyncCore

final class ApiDecodingTests: XCTestCase {

    private let decoder = JSONDecoder()

    func test_照片列表() throws {
        let json = """
        {"status":"ok","total":2,"offset":0,"limit":300,"items":[
          {"id":"3d4f","md5":"aaa","userId":"u1","userName":"王家胜","name":"IMG_1.HEIC",
           "mimeType":"image/heic","mediaType":"photo","size":204800,"album":"2026",
           "takenAt":1766000000000,"uploadedAt":1766000001000,"width":4032,"height":3024,
           "duration":0,"deviceId":"","deviceName":"","deleted":false,"deletedAt":0,
           "contentUrl":"/photobackup/api/photos/3d4f/content","thumbUrl":"/photobackup/api/photos/3d4f/thumb"},
          {"id":"be01","md5":"bbb","userId":"u1","userName":"王家胜","name":"MOV_1.MOV",
           "mimeType":"video/quicktime","mediaType":"video","size":9000000,"album":"2026",
           "takenAt":1766000100000,"uploadedAt":1766000200000,"width":1920,"height":1080,
           "duration":12000,"deviceId":"d","deviceName":"iPhone","deleted":false,"deletedAt":0,
           "contentUrl":"/photobackup/api/photos/be01/content","thumbUrl":"/photobackup/api/photos/be01/thumb"}]}
        """.data(using: .utf8)!
        let page = try decoder.decode(PhotoListPage.self, from: json)
        XCTAssertEqual(page.total, 2)
        XCTAssertEqual(page.items.count, 2)
        XCTAssertEqual(page.items[0].name, "IMG_1.HEIC")
        XCTAssertEqual(page.items[0].size, 204800)
        XCTAssertFalse(page.items[0].isVideo)
        XCTAssertTrue(page.items[1].isVideo)
        XCTAssertEqual(page.items[1].duration, 12000)
    }

    func test_字段缺省时不崩() throws {
        let json = #"{"status":"ok","total":0,"offset":0,"limit":60,"items":[{"id":"abc"}]}"#.data(using: .utf8)!
        let page = try decoder.decode(PhotoListPage.self, from: json)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items[0].id, "abc")
        XCTAssertEqual(page.items[0].name, "")
        XCTAssertEqual(page.items[0].size, 0)
        XCTAssertFalse(page.items[0].deleted)
    }

    func test_分片会话状态() throws {
        let json = """
        {"status":"ok","uploadId":"up-7","state":"uploading","totalSize":10000,"chunkSize":4194304,
         "chunkCount":1,"ranges":[[0,4096]],"doneBytes":4096,"photoId":"","md5":"","sha256":"","size":0}
        """.data(using: .utf8)!
        let session = try decoder.decode(UploadSession.self, from: json)
        XCTAssertEqual(session.uploadId, "up-7")
        XCTAssertEqual(session.ranges, [[0, 4096]])
        XCTAssertEqual(session.doneBytes, 4096)
        XCTAssertEqual(
            ChunkPlanner.pendingChunks(total: session.totalSize, done: session.ranges, chunkSize: session.chunkSize),
            [ByteRange(start: 4096, end: 10000)]
        )
    }

    func test_MD5批量查询结果() throws {
        let json = """
        {"status":"ok","total":3,"found":2,"items":[
          {"md5":"m1","state":"active","id":"c1"},
          {"md5":"m2","state":"deleted","id":"c2"}],
         "missing":["m3"]}
        """.data(using: .utf8)!
        let result = try decoder.decode(Md5QueryResult.self, from: json)
        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.items[1].state, "deleted")
        XCTAssertEqual(result.missing, ["m3"])
    }

    func test_错误与墓碑响应() throws {
        let err = #"{"status":"error","message":"缺少用户名：请先在 App 中填写中文名称"}"#.data(using: .utf8)!
        let reply = try decoder.decode(ApiReply.self, from: err)
        XCTAssertEqual(reply.status, "error")
        XCTAssertTrue(reply.message.contains("用户名"))

        let conflict = #"{"status":"deleted","message":"该照片已从云端删除，禁止再次上传","id":"c1"}"#.data(using: .utf8)!
        let deleted = try decoder.decode(ApiReply.self, from: conflict)
        XCTAssertEqual(deleted.status, "deleted")
        XCTAssertEqual(deleted.id, "c1")
    }

    func test_探活响应() throws {
        let json = """
        {"status":"ok","service":"photobackup","version":"1.1.2","maxFileSize":535822336,
         "chunked":true,"chunkSize":4194304,"diskTotalBytes":100,"diskUsedBytes":40,"diskFreeBytes":60,"time":1}
        """.data(using: .utf8)!
        let ping = try decoder.decode(PingInfo.self, from: json)
        XCTAssertEqual(ping.maxFileSize, 535822336)
        XCTAssertTrue(ping.chunked)
        XCTAssertEqual(ping.chunkSize, 4194304)
    }

    func test_发现报文推导接口地址() throws {
        let json = """
        {"type":"server","version":1,"name":"WH00990","ip":"192.168.0.116","port":8080,
         "scheme":"http","baseUrl":"http://192.168.0.116:8080","udpPort":8098,
         "services":[{"id":"photobackup","context":"/photobackup","api":"/api",
                      "url":"http://192.168.0.116:8080/photobackup/api"},
                     {"id":"apk-update","context":"/appupdate","api":"/api",
                      "url":"http://192.168.0.116:8080/appupdate/api"}],
         "timestamp":1766000000000}
        """.data(using: .utf8)!
        let server = try JSONDecoder().decode(ServerInfo.self, from: json)
        XCTAssertEqual(server.services.count, 2)
        XCTAssertEqual(BackupEndpoints.base(from: server)?.absoluteString, "http://192.168.0.116:8080/photobackup/api/")
    }

    func test_服务清单缺失时退化到默认上下文() throws {
        let server = ServerInfo(name: "manual", ip: "192.168.0.116", port: 8080)
        XCTAssertTrue(server.services.isEmpty)
        XCTAssertEqual(BackupEndpoints.base(from: server)?.absoluteString, "http://192.168.0.116:8080/photobackup/api/")
    }

    func test_手工地址解析() {
        XCTAssertEqual(
            BackupEndpoints.manual("http://192.168.0.116:8080").flatMap { BackupEndpoints.base(from: $0) }?.absoluteString,
            "http://192.168.0.116:8080/photobackup/api/"
        )
        XCTAssertEqual(
            BackupEndpoints.manual("192.168.0.116:8080")?.port, 8080
        )
        XCTAssertEqual(
            BackupEndpoints.manual("192.168.0.116")?.port, 8080
        )
        XCTAssertEqual(
            BackupEndpoints.manual("192.168.0.116:8080/photobackup/api")
                .flatMap { BackupEndpoints.base(from: $0) }?.absoluteString,
            "http://192.168.0.116:8080/photobackup/api" + "/"
        )
        XCTAssertNil(BackupEndpoints.manual("   "))
    }
}
