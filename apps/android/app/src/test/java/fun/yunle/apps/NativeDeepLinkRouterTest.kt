package `fun`.yunle.apps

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
}
