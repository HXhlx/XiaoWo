import CoreLocation
import Foundation

/// iOS peer of the foreground location contract. Uses CLLocationManager only. Foreground-only: the
/// app asks While-In-Use permission through its existing permission_handler flow, and every call
/// degrades to nil instead of throwing so a refused or unavailable fix never blocks recording.
///
/// This file is not compiled or run on the Linux build host (no iOS toolchain); it mirrors the
/// Android LocationHostApiImpl.
final class LocationHostApiImpl: NSObject, LocationHostApi, CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private var currentCompletion: ((Result<LocationFix?, Error>) -> Void)?
  private var timeoutWork: DispatchWorkItem?

  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }

  private func authorized() -> Bool {
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways:
      return true
    default:
      return false
    }
  }

  func isServiceEnabled() throws -> Bool {
    return CLLocationManager.locationServicesEnabled()
  }

  func getLastKnown() throws -> LocationFix? {
    guard authorized() else { return nil }
    return manager.location.map(LocationFix.from)
  }

  func getCurrent(timeoutMs: Int64, completion: @escaping (Result<LocationFix?, Error>) -> Void) {
    guard authorized(), CLLocationManager.locationServicesEnabled() else {
      completion(.success(nil))
      return
    }
    currentCompletion = completion
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, let pending = self.currentCompletion else { return }
      self.currentCompletion = nil
      self.manager.stopUpdatingLocation()
      pending(.success(nil))
    }
    timeoutWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(1, Int(timeoutMs))), execute: work)
    manager.requestLocation()
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let pending = currentCompletion else { return }
    currentCompletion = nil
    timeoutWork?.cancel()
    timeoutWork = nil
    if let location = locations.last {
      pending(.success(LocationFix.from(location)))
    } else {
      pending(.success(nil))
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    guard let pending = currentCompletion else { return }
    currentCompletion = nil
    timeoutWork?.cancel()
    timeoutWork = nil
    // A location failure is never fatal to capture: resolve null, not the error.
    pending(.success(nil))
  }
}

private extension LocationFix {
  static func from(_ location: CLLocation) -> LocationFix {
    let latitude = (location.coordinate.latitude * 1000).rounded() / 1000
    let longitude = (location.coordinate.longitude * 1000).rounded() / 1000
    return LocationFix(
      latitude: latitude,
      longitude: longitude,
      altitude: nil,
      accuracy: location.horizontalAccuracy >= 0 ? location.horizontalAccuracy : nil,
      timeMs: Int64(location.timestamp.timeIntervalSince1970 * 1000)
    )
  }
}