package com.friend.ios.location

import android.content.Context
import android.location.Location
import android.location.LocationManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * JVM tests against Robolectric's LocationManager shadow. They cover the deterministic paths of the
 * foreground location host: whether a provider is enabled, the freshest cached fix, and that a
 * missing provider yields null (a fix is never fabricated, and nothing throws). The async
 * single-update path (a live fix) and the timeout are exercised by the Dart unit tests around
 * ConversationLocationCapture, which inject the gateway.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class LocationManagerHostApiTest {

    private lateinit var context: Context
    private val impl by lazy { LocationHostApiImpl(context) }

    @Before
    fun setup() {
        context = RuntimeEnvironment.getApplication()
        shadowOf(context as android.app.Application).grantPermissions(
            android.Manifest.permission.ACCESS_FINE_LOCATION,
            android.Manifest.permission.ACCESS_COARSE_LOCATION,
        )
    }

    private fun shadowManager() = shadowOf(context.getSystemService(Context.LOCATION_SERVICE) as LocationManager)

    @Test
    fun serviceDisabledWhenNoProviderEnabled() {
        shadowManager().setProviderEnabled(LocationManager.NETWORK_PROVIDER, false)
        shadowManager().setProviderEnabled(LocationManager.GPS_PROVIDER, false)
        assertTrue(!impl.isServiceEnabled())
    }

    @Test
    fun serviceEnabledWhenGpsEnabled() {
        shadowManager().setProviderEnabled(LocationManager.GPS_PROVIDER, true)
        assertTrue(impl.isServiceEnabled())
    }

    @Test
    fun lastKnownReturnsTheCachedFix() {
        val sm = shadowManager()
        sm.setProviderEnabled(LocationManager.NETWORK_PROVIDER, true)
        val fix = Location(LocationManager.NETWORK_PROVIDER).apply {
            latitude = 30.0
            longitude = 40.0
            time = 2000
        }
        sm.setLastKnownLocation(LocationManager.NETWORK_PROVIDER, fix)
        val result = impl.getLastKnown()
        assertEquals(30.0, result?.latitude ?: 0.0, 0.0)
        assertEquals(40.0, result?.longitude ?: 0.0, 0.0)
        assertEquals(2000L, result?.timeMs)
    }

    @Test
    fun lastKnownNullWhenNoCachedFix() {
        assertNull(impl.getLastKnown())
    }

    @Test
    fun currentResolvesNullWithoutAProvider() {
        shadowManager().setProviderEnabled(LocationManager.GPS_PROVIDER, false)
        shadowManager().setProviderEnabled(LocationManager.NETWORK_PROVIDER, false)
        var called = false
        var value: LocationFix? = null
        impl.getCurrent(200L) { result ->
            called = true
            value = result.getOrNull()
        }
        assertTrue(called)
        assertNull(value)
    }
}
