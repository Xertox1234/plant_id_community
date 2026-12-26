import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether [value] failed and has nothing to show. While Riverpod waits to retry
/// by itself, it has failed too, and it says so even after the reader has asked
/// again. So [asked] is the trace of the failure they pressed "Try again" on:
/// every failure has its own.
bool hasFailed(AsyncValue<Object?> value, {required StackTrace? asked}) =>
    value.hasError &&
    !value.hasValue &&
    (value.retrying || !value.isLoading) &&
    !identical(value.stackTrace, asked);
