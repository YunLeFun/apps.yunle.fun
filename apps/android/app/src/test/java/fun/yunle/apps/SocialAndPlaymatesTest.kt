package `fun`.yunle.apps

import `fun`.yunle.apps.account.AuthorizedAccount
import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.social.Playmate
import `fun`.yunle.apps.social.PublicAccountProfile
import `fun`.yunle.apps.social.RecentPlaymatesStore
import `fun`.yunle.apps.social.RoomInviteError
import `fun`.yunle.apps.social.RoomInviteException
import `fun`.yunle.apps.social.RoomInviteFriend
import `fun`.yunle.apps.social.RoomInviteService
import `fun`.yunle.apps.social.UserLink
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.BufferedInputStream
import java.io.Closeable
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors

class SocialAndPlaymatesTest {
    private data class Req(
        val method: String,
        val path: String,
        val headers: Map<String, String>,
        val body: String,
    )

    private data class Res(
        val status: Int = 200,
        val body: String = "{}",
    )

    private class StubServer(private val handler: (Req) -> Res) : Closeable {
        private val server = ServerSocket(0, 20, InetAddress.getByName("127.0.0.1"))
        private val pool = Executors.newCachedThreadPool()
        val requests = ConcurrentLinkedQueue<Req>()
        val origin: String get() = "http://127.0.0.1:${server.localPort}"

        init {
            pool.execute {
                while (!server.isClosed) {
                    val sock = runCatching { server.accept() }.getOrNull() ?: break
                    pool.execute {
                        sock.use { s ->
                            val input = BufferedInputStream(s.getInputStream())
                            val buf = ArrayList<Byte>()
                            while (true) {
                                val b = input.read()
                                if (b == -1) return@use
                                buf.add(b.toByte())
                                val n = buf.size
                                if (n >= 4 &&
                                    buf[n - 4] == '\r'.code.toByte() &&
                                    buf[n - 3] == '\n'.code.toByte() &&
                                    buf[n - 2] == '\r'.code.toByte() &&
                                    buf[n - 1] == '\n'.code.toByte()
                                ) {
                                    break
                                }
                            }
                            val lines = buf.toByteArray().toString(Charsets.UTF_8).split("\r\n").filter { it.isNotEmpty() }
                            if (lines.isEmpty()) return@use
                            val first = lines.first().split(' ')
                            val method = first.getOrElse(0) { "GET" }
                            val path = first.getOrElse(1) { "/" }
                            val headers = linkedMapOf<String, String>()
                            lines.drop(1).forEach { line ->
                                val colon = line.indexOf(':')
                                if (colon > 0) {
                                    headers[line.substring(0, colon).trim().lowercase()] = line.substring(colon + 1).trim()
                                }
                            }
                            val len = headers["content-length"]?.toIntOrNull() ?: 0
                            val bodyBytes = ByteArray(len)
                            var offset = 0
                            while (offset < len) {
                                val r = input.read(bodyBytes, offset, len - offset)
                                if (r <= 0) break
                                offset += r
                            }
                            val req = Req(method, path, headers, bodyBytes.toString(Charsets.UTF_8))
                            requests.add(req)
                            val res = handler(req)
                            val payload = res.body.toByteArray(Charsets.UTF_8)
                            val header = "HTTP/1.1 ${res.status} OK\r\n" +
                                "Content-Type: application/json; charset=utf-8\r\n" +
                                "Content-Length: ${payload.size}\r\n" +
                                "Connection: close\r\n\r\n"
                            s.getOutputStream().write(header.toByteArray(Charsets.UTF_8))
                            s.getOutputStream().write(payload)
                            s.getOutputStream().flush()
                        }
                    }
                }
            }
        }

        override fun close() {
            runCatching { server.close() }
            pool.shutdownNow()
        }
    }

    @Test
    fun userLinkAndDeepLinkParsingValidateIdentifiers() {
        assertTrue(UserLink.valid("alice_01"))
        assertFalse(UserLink.valid("../admin"))
        assertFalse(UserLink.valid(""))
        assertEquals("alice", UserLink.parseProfileUrl("https://yunle.fun/u/alice"))
        assertEquals("alice", UserLink.parseProfileUrl("https://www.yunle.fun/u/alice/"))
        assertEquals("alice", UserLink.parseProfileUrl("https://apps.yunle.fun/u/alice"))
        assertEquals("alice", UserLink.parseProfileUrl("yunlefun://u/alice"))
        assertNull(UserLink.parseProfileUrl("https://evil.example/u/alice"))
        assertNull(UserLink.parseProfileUrl("https://yunle.fun/u/alice?tab=1"))
        assertEquals("alice", UserLink.identifier("@alice"))
        assertEquals("alice", UserLink.identifier("https://yunle.fun/u/alice"))
        assertEquals(
            NativeDestination.UserProfile("alice"),
            NativeDeepLinkRouter.parse("https://yunle.fun/u/alice"),
        )
    }

    @Test
    fun publicProfileAndAchievementsParseAndOrderEquippedFirst() {
        val json = JSONObject()
            .put("userId", "u_100")
            .put("nickname", "小云")
            .put("login", "xiaoyun")
            .put("isMember", true)
            .put("followersCount", 12)
            .put("followingCount", 5)
            .put("hideFollowers", false)
            .put(
                "cloudAchievements",
                JSONObject()
                    .put("equippedId", "ach_2")
                    .put(
                        "items",
                        JSONArray()
                            .put(JSONObject().put("id", "ach_1").put("name", "初来乍到").put("unlockedAt", 1700000.0))
                            .put(JSONObject().put("id", "ach_locked").put("name", "未解锁").put("goal", 10).put("progress", 2))
                            .put(JSONObject().put("id", "ach_2").put("name", "桌游达人").put("goal", 5).put("progress", 5)),
                    ),
            )
        val profile = PublicAccountProfile.fromJson(json)
        assertNotNull(profile)
        assertEquals("小云", profile!!.displayName)
        assertEquals("https://yunle.fun/u/xiaoyun", profile.profileLink)
        val achievements = requireNotNull(profile.cloudAchievements)
        val unlocked = achievements.unlockedItems
        assertEquals(listOf("ach_2", "ach_1"), unlocked.map { it.id })
        assertEquals("ach_2", achievements.equipped?.id)
    }

    @Test
    fun roomInviteServiceEndpointsAuthAndErrorMapping() = runBlocking {
        val identity = AuthorizedAccount(userID = "me_1", accessToken = "tok_social_secret")
        var sendResponse = """{"ok":true}"""
        var friendsStatus = 200

        StubServer { req ->
            when {
                req.method == "GET" && req.path.startsWith("/v1/social/room-invites/friends") -> {
                    assertEquals("Bearer tok_social_secret", req.headers["authorization"])
                    if (friendsStatus != 200) {
                        Res(status = friendsStatus)
                    } else {
                        Res(
                            body = JSONObject()
                                .put(
                                    "items",
                                    JSONArray().put(
                                        JSONObject()
                                            .put("userId", "u_friend")
                                            .put("login", "bob")
                                            .put("nickname", "鲍勃")
                                            .put("playing", true)
                                            .put("inviteCode", "2345AB"),
                                    ),
                                )
                                .put("nextSkip", JSONObject.NULL)
                                .toString(),
                        )
                    }
                }
                req.method == "GET" && req.path.startsWith("/v1/social/room-invites") -> Res(
                    body = JSONObject()
                        .put(
                            "items",
                            JSONArray().put(
                                JSONObject()
                                    .put("id", "inv_1")
                                    .put("type", "room_invite")
                                    .put("actor", JSONObject().put("nickname", "鲍勃"))
                                    .put("roomInvite", JSONObject().put("inviteCode", "2345AB").put("gameId", "gomoku")),
                            ),
                        )
                        .put("nextSkip", JSONObject.NULL)
                        .toString(),
                )
                req.method == "POST" && req.path == "/v1/social/room-invites" -> Res(body = sendResponse)
                req.method == "POST" && req.path == "/v1/social/room-invites/inv_1/defer" -> Res(body = """{"ok":true}""")
                req.method == "GET" && req.path == "/v1/account/profiles?login=bob" -> {
                    // MUST NOT leak Authorization header on public profile lookup!
                    assertNull(req.headers["authorization"])
                    Res(
                        body = JSONObject()
                            .put("userId", "u_friend")
                            .put("login", "bob")
                            .put("nickname", "鲍勃")
                            .toString(),
                    )
                }
                req.method == "GET" && req.path == "/v1/social/relations/u_friend" ->
                    Res(body = """{"isFollowing":true,"isFollowedBy":true}""")
                req.method == "PUT" && req.path == "/v1/social/following/u_friend" ->
                    Res(body = """{"following":true}""")
                req.method == "DELETE" && req.path == "/v1/social/following/u_friend" ->
                    Res(body = """{"following":false}""")
                else -> Res(status = 404)
            }
        }.use { server ->
            val service = RoomInviteService(apiOrigin = server.origin)

            val friendsPage = service.friends(skip = 0, identity = identity)
            assertEquals(1, friendsPage.items.size)
            assertEquals("鲍勃", friendsPage.items.first().displayName)

            val messagesPage = service.messages(skip = 0, identity = identity)
            assertEquals(1, messagesPage.items.size)
            assertEquals("2345AB", messagesPage.items.first().intent?.inviteCode)

            val profile = service.publicUser("bob")
            assertEquals("u_friend", profile?.userId)

            val rel = service.relation("u_friend", identity)
            assertTrue(rel.isFriend)
            service.setFollowing(true, "u_friend", identity)
            service.setFollowing(false, "u_friend", identity)

            val roomIntent = NativeGameRoomIntent.parseInput("2345AB")
            val friend = RoomInviteFriend(userId = "u_friend", nickname = "鲍勃")
            service.send(roomIntent, friend, identity)
            service.replyLater("inv_1", identity)

            // Error code mapping
            sendResponse = """{"ok":false,"code":"not_mutual"}"""
            try {
                service.send(roomIntent, friend, identity)
                fail("Expected NOT_MUTUAL")
            } catch (e: RoomInviteException) {
                assertEquals(RoomInviteError.NOT_MUTUAL, e.error)
            }

            friendsStatus = 401
            try {
                service.friends(0, identity)
                fail("Expected UNAUTHORIZED")
            } catch (e: RoomInviteException) {
                assertEquals(RoomInviteError.UNAUTHORIZED, e.error)
            }
        }
    }

    @Test
    fun recentPlaymatesStoreIsolatesAccountsCapsAtThirtyAndClears() {
        val dir = Files.createTempDirectory("yunle-playmates").toFile()
        try {
            val store = RecentPlaymatesStore(dir)
            store.activate("uid_A")
            val batch = (1..35).map { idx ->
                Playmate(userId = "mate_$idx", nickname = "伙伴$idx", gameId = "gomoku")
            } + Playmate(userId = "uid_A", nickname = "自己", gameId = "gomoku")
            store.add(batch, forUid = "uid_A")
            assertEquals(RecentPlaymatesStore.MAX_ITEMS, store.items.value.size)
            assertTrue(store.items.value.none { it.userId == "uid_A" })

            // Switch to uid_B -> isolated empty list
            store.activate("uid_B")
            assertTrue(store.items.value.isEmpty())

            // Switch back to uid_A -> persisted list restored
            store.activate("uid_A")
            assertEquals(RecentPlaymatesStore.MAX_ITEMS, store.items.value.size)

            // removeAccount deletes uid_A file
            store.removeAccount("uid_A")
            store.activate("uid_A")
            assertTrue(store.items.value.isEmpty())
        } finally {
            dir.deleteRecursively()
        }
    }
}
