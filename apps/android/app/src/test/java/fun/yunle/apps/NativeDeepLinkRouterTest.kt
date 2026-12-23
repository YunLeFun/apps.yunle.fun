package `fun`.yunle.apps

import `fun`.yunle.apps.games.NativeGameRoomIntent
import `fun`.yunle.apps.support.SupportLink
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeDeepLinkRouterTest {
    @Test
    fun workshopLinkNormalizesAndRejectsDisallowedCharacters() {
        assertEquals("2345AB", WorkshopLink.normalize(" 2345ab "))
        assertNull(WorkshopLink.normalize("2345IO"))
        assertNull(WorkshopLink.normalize("2345L0"))
        assertNull(WorkshopLink.normalize("23451A"))
        assertNull(WorkshopLink.normalize("2345A"))

        assertEquals("2345AB", WorkshopLink.parse("https://apps.yunle.fun/w/2345ab/"))
        assertNull(WorkshopLink.parse("https://apps.yunle.fun/w/2345AB?from=qr"))
        assertNull(WorkshopLink.parse("https://user@apps.yunle.fun/w/2345AB"))
        assertNull(WorkshopLink.parse("https://evil.example.com/w/2345AB"))
    }

    @Test
    fun parsesUniversalAndCustomSchemeDestinationsAndRejectsMalformed() {
        assertEquals(
            NativeDestination.Application("cook"),
            NativeDeepLinkRouter.parse("https://apps.yunle.fun/app/cook"),
        )
        assertEquals(
            NativeDestination.Workshop("2345AB"),
            NativeDeepLinkRouter.parse("https://apps.yunle.fun/w/2345ab/"),
        )
        assertEquals(
            NativeDestination.Developer("YunYouJun"),
            NativeDeepLinkRouter.parse("https://apps.yunle.fun/developer/YunYouJun"),
        )
        assertEquals(
            NativeDestination.Application("cook"),
            NativeDeepLinkRouter.parse("yunlefun://app/cook"),
        )
        assertEquals(
            NativeDestination.Workshop("2345AB"),
            NativeDeepLinkRouter.parse("yunlefun://workshop/2345ab"),
        )
        assertEquals(
            NativeDestination.Developer("YunYouJun"),
            NativeDeepLinkRouter.parse("yunlefun://developer/YunYouJun"),
        )

        assertNull(NativeDeepLinkRouter.parse(null))
        assertNull(NativeDeepLinkRouter.parse("https://apps.yunle.fun/app/cook?foo=bar"))
        assertNull(NativeDeepLinkRouter.parse("https://apps.yunle.fun/app/cook#frag"))
        assertNull(NativeDeepLinkRouter.parse("https://user@apps.yunle.fun/app/cook"))
        assertNull(NativeDeepLinkRouter.parse("https://apps.yunle.fun/app/../etc"))
        assertNull(NativeDeepLinkRouter.parse("http://apps.yunle.fun/app/cook"))
    }

    @Test
    fun retiredAuthorizationLinksAreNotDestinations() {
        assertNull(NativeDeepLinkRouter.parse("https://www.yunle.fun/auth/app?client_id=legacy"))
        assertNull(NativeDeepLinkRouter.parse("yunlefun://auth/sso"))
    }

    @Test
    fun supportLinksParseDirectAndLandingAndRejectMalformed() {
        assertEquals(
            NativeDestination.Support(SupportLink.Compose("cook")),
            NativeDeepLinkRouter.parse("https://support.yunle.fun/contact?product=cook"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Board(null)),
            NativeDeepLinkRouter.parse("https://support.yunle.fun/feedback?product=unknown"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Roadmap("https://support.yunle.fun/roadmap?product=cook&item=item_12")),
            NativeDeepLinkRouter.parse("https://support.yunle.fun/roadmap?product=cook&item=item_12"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Tickets(null)),
            NativeDeepLinkRouter.parse("https://support.yunle.fun/tickets"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Tickets("tk_101")),
            NativeDeepLinkRouter.parse("https://support.yunle.fun/tickets/tk_101"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Compose("www")),
            NativeDeepLinkRouter.parse("https://apps.yunle.fun/ulink/support/contact?product=www"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Board("cook")),
            NativeDeepLinkRouter.parse("https://apps.yunle.fun/ulink/support/feedback?product=cook"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Roadmap("https://support.yunle.fun/roadmap?product=www")),
            NativeDeepLinkRouter.parse("https://apps.yunle.fun/ulink/support/roadmap?product=www&item=item_12"),
        )
        assertEquals(
            NativeDestination.Support(SupportLink.Tickets(null)),
            NativeDeepLinkRouter.parse("https://apps.yunle.fun/ulink/support/tickets"),
        )

        // Rejected support URLs
        assertNull(SupportLink.parse("https://support.yunle.fun/tickets/new"))
        assertNull(SupportLink.parse("https://support.yunle.fun/tickets/tk_101?tab=messages"))
        assertNull(SupportLink.parse("https://apps.yunle.fun/ulink/support/tickets/tk_101"))
        assertNull(SupportLink.parse("https://support.yunle.fun/contact?product=cook&product=www"))
        assertNull(SupportLink.parse("https://support.yunle.fun/tickets/tk_101#access=secret"))
        assertNull(SupportLink.parse("http://support.yunle.fun/contact"))
        assertNull(SupportLink.parse("https://user@support.yunle.fun/contact"))
        assertNull(SupportLink.parse("https://support.yunle.fun:8443/contact"))
        assertNull(SupportLink.parse("https://support.yunle.fun/contact?padding=${"a".repeat(2050)}"))
    }

    @Test
    fun playRoomAndGameLinksParseAndRejectMalformed() {
        assertEquals(
            NativeDestination.GameRoom(NativeGameRoomIntent("ABC234", NativeGameRoomIntent.Role.PLAYER)),
            NativeDeepLinkRouter.parse("https://play.yunle.fun/room/ABC234"),
        )
        assertEquals(
            NativeDestination.GameRoom(NativeGameRoomIntent("ABC234", NativeGameRoomIntent.Role.SPECTATOR)),
            NativeDeepLinkRouter.parse("https://play.yunle.fun/room/ABC234?role=spectator"),
        )
        assertEquals(
            NativeDestination.GameRoom(NativeGameRoomIntent("ABC234", NativeGameRoomIntent.Role.PLAYER)),
            NativeDeepLinkRouter.parse("https://play.yunle.fun/room/ABC234#invite?game=%E4%BA%94%E5%AD%90%E6%A3%8B&from=%E5%B0%8F%E4%BA%91"),
        )
        assertEquals(
            NativeDestination.Game("gomoku", null),
            NativeDeepLinkRouter.parse("https://play.yunle.fun/games/gomoku"),
        )
        assertEquals(
            NativeDestination.Game("gomoku", "online"),
            NativeDeepLinkRouter.parse("https://play.yunle.fun/games/gomoku/online"),
        )

        assertNull(NativeDeepLinkRouter.parse("https://play.yunle.fun/room/ABC234?role=spectator#invite?game=a&from=b"))
        assertNull(NativeDeepLinkRouter.parse("https://play.yunle.fun/room/ABC234#other"))
        assertNull(NativeDeepLinkRouter.parse("https://play.yunle.fun/games/gomoku?foo=1"))
        assertNull(NativeDeepLinkRouter.parse("https://play.yunle.fun/games/gomoku/online/extra"))
    }
}
