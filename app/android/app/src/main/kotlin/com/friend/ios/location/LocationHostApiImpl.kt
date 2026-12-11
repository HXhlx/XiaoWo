package com.friend.ios.location

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat

/**
 * Android peer of the foreground location contract. Uses the platform [LocationManager] only, so
 * the APK carries no Google Play services location classes.
 *
 * Foreground-only: the app holds while-in-use permission (granted through its existing
 * permission_handler flow) and calls this while visible. Nothing here requests a permission or
 * touches ACCESS_BACKGROUND_LOCATION. Every call degrades to null instead of throwing: a missing
 * permission, a disabled provider, or a timeout must never block recording.
 */
class LocationHostApiImpl(private val context: Context) : LocationHostApi {

    private val locationManager: LocationManager?
        get() = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager

    private fun hasPermission(): Boolean {
        val fine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION)
        return fine == PackageManager.PERMISSION_GRANTED || coarse == PackageManager.PERMISSION_GRANTED
    }

    override fun isServiceEnabled(): Boolean {
        val manager = locationManager ?: return false
        return try {
            manager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    override fun getLastKnown(): LocationFix? {
        if (!hasPermission()) return null
        val manager = locationManager ?: return null
        return try {
            val providers = manager.getProviders(true)
            val fixes = providers.mapNotNull { provider ->
                runCatching { manager.getLastKnownLocation(provider) }.getOrNull()
            }
            fixes.maxByOrNull { it.time }?.toFix()
        } catch (_: Exception) {
            null
        }
    }

    @SuppressLint("MissingPermission")
    override fun getCurrent(timeoutMs: Long, callback: (Result<LocationFix?>) -> Unit) {
        if (!hasPermission()) {
            callback(Result.success(null))
            return
        }
        val manager = locationManager ?: run {
            callback(Result.success(null))
            return
        }
        val handler = Handler(Looper.getMainLooper())
        var finished = false
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                if (finished) return
                finished = true
                handler.removeCallbacksAndMessages(null)
                runCatching { manager.removeUpdates(this) }
                callback(Result.success(location.toFix()))
            }

            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
        }
        try {
            val provider = when {
                manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
                manager.isProviderEnabled(LocationManager.GPS_PROVIDER) -> LocationManager.GPS_PROVIDER
                else -> null
            }
            if (provider == null) {
                callback(Result.success(null))
                return
            }
            // One-shot single update; the timeout resolves null so a slow fix never holds the caller.
            manager.requestLocationUpdates(provider, 0L, 0f, listener, Looper.getMainLooper())
            handler.postDelayed({
                if (finished) return@postDelayed
                finished = true
                runCatching { manager.removeUpdates(listener) }
                callback(Result.success(null))
            }, timeoutMs.coerceAtLeast(1L))
        } catch (e: SecurityException) {
            if (!finished) {
                finished = true
                callback(Result.success(null))
            }
        } catch (e: Exception) {
            if (!finished) {
                finished = true
                callback(Result.failure(e))
            }
        }
    }

    private fun Location.toFix() = LocationFix(
        latitude = latitude,
        longitude = longitude,
        altitude = if (hasAltitude()) altitude else null,
        accuracy = if (hasAccuracy()) accuracy.toDouble() else null,
        timeMs = time,
    )
}
