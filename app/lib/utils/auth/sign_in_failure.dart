import 'dart:async';
import 'dart:io';

import 'package:omi/utils/analytics/registry/events.g.dart';

SignInStartedProvider? signInProvider(String provider) {
  return switch (provider) {
    'apple' => SignInStartedProvider.apple,
    'google' => SignInStartedProvider.google,
    _ => null,
  };
}

SignInFailedProvider? signInFailedProvider(String provider) {
  return switch (provider) {
    'apple' => SignInFailedProvider.apple,
    'google' => SignInFailedProvider.google,
    _ => null,
  };
}

SignInFailureDetailProvider? signInFailureDetailProvider(String provider) {
  return switch (provider) {
    'apple' => SignInFailureDetailProvider.apple,
    'google' => SignInFailureDetailProvider.google,
    _ => null,
  };
}

/// `Sign In Failed` with its closed class, then `Sign In Failure Detail` with the
/// provider's own code whenever an error object exists. Unknown providers emit nothing.
///
/// The external OAuth/Firebase providers this once classified were removed with
/// the SDK (owner's 2026-12-09 decision); the closed classes stay so the typed
/// event registry keeps compiling and any legacy caller still classifies
/// transport errors.
List<RegisteredEvent> signInFailureEvents(String provider, {Object? error, bool cancelled = false}) {
  final failed = signInFailedProvider(provider);
  final detail = signInFailureDetailProvider(provider);
  if (failed == null || detail == null) return const [];
  return [
    SignInFailed(
      provider: failed,
      errorClass: cancelled || error == null ? SignInFailedErrorClass.cancelled : classifySignInFailure(error),
    ),
    if (error != null) SignInFailureDetail(provider: detail, errorCode: classifySignInFailureCode(error)),
  ];
}

/// True only when the user dismissed a provider sheet themselves. No external
/// provider sheets remain, so this is always false.
bool isSignInCancellation(Object error) => false;

/// Closed class for `Sign In Failed`. Raw exception text never leaves this function.
SignInFailedErrorClass classifySignInFailure(Object error) {
  if (error is SocketException || error is TimeoutException || error is HttpException) {
    return SignInFailedErrorClass.network;
  }
  return SignInFailedErrorClass.unknown;
}

/// Closed code for `Sign In Failure Detail`: never the raw message.
SignInFailureDetailErrorCode classifySignInFailureCode(Object error) {
  if (error is TimeoutException) return SignInFailureDetailErrorCode.timeout;
  if (error is SocketException || error is HttpException) return SignInFailureDetailErrorCode.network;
  return SignInFailureDetailErrorCode.other;
}
