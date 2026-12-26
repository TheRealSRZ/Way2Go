// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'browser_share.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$BrowserShareEvent {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is BrowserShareEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'BrowserShareEvent()';
}


}

/// @nodoc
class $BrowserShareEventCopyWith<$Res>  {
$BrowserShareEventCopyWith(BrowserShareEvent _, $Res Function(BrowserShareEvent) __);
}


/// Adds pattern-matching-related methods to [BrowserShareEvent].
extension BrowserShareEventPatterns on BrowserShareEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( BrowserShareEvent_Opened value)?  opened,TResult Function( BrowserShareEvent_Started value)?  started,TResult Function( BrowserShareEvent_Progress value)?  progress,TResult Function( BrowserShareEvent_Finished value)?  finished,TResult Function( BrowserShareEvent_Stopped value)?  stopped,TResult Function( BrowserShareEvent_Ended value)?  ended,required TResult orElse(),}){
final _that = this;
switch (_that) {
case BrowserShareEvent_Opened() when opened != null:
return opened(_that);case BrowserShareEvent_Started() when started != null:
return started(_that);case BrowserShareEvent_Progress() when progress != null:
return progress(_that);case BrowserShareEvent_Finished() when finished != null:
return finished(_that);case BrowserShareEvent_Stopped() when stopped != null:
return stopped(_that);case BrowserShareEvent_Ended() when ended != null:
return ended(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( BrowserShareEvent_Opened value)  opened,required TResult Function( BrowserShareEvent_Started value)  started,required TResult Function( BrowserShareEvent_Progress value)  progress,required TResult Function( BrowserShareEvent_Finished value)  finished,required TResult Function( BrowserShareEvent_Stopped value)  stopped,required TResult Function( BrowserShareEvent_Ended value)  ended,}){
final _that = this;
switch (_that) {
case BrowserShareEvent_Opened():
return opened(_that);case BrowserShareEvent_Started():
return started(_that);case BrowserShareEvent_Progress():
return progress(_that);case BrowserShareEvent_Finished():
return finished(_that);case BrowserShareEvent_Stopped():
return stopped(_that);case BrowserShareEvent_Ended():
return ended(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( BrowserShareEvent_Opened value)?  opened,TResult? Function( BrowserShareEvent_Started value)?  started,TResult? Function( BrowserShareEvent_Progress value)?  progress,TResult? Function( BrowserShareEvent_Finished value)?  finished,TResult? Function( BrowserShareEvent_Stopped value)?  stopped,TResult? Function( BrowserShareEvent_Ended value)?  ended,}){
final _that = this;
switch (_that) {
case BrowserShareEvent_Opened() when opened != null:
return opened(_that);case BrowserShareEvent_Started() when started != null:
return started(_that);case BrowserShareEvent_Progress() when progress != null:
return progress(_that);case BrowserShareEvent_Finished() when finished != null:
return finished(_that);case BrowserShareEvent_Stopped() when stopped != null:
return stopped(_that);case BrowserShareEvent_Ended() when ended != null:
return ended(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( int visitor,  String ip,  String? browser,  String? system,  bool quantumSafe)?  opened,TResult Function( int visitor,  int? file,  BigInt sent,  BigInt size)?  started,TResult Function( int visitor,  int? file,  BigInt sent)?  progress,TResult Function( int visitor,  int? file)?  finished,TResult Function( int visitor,  int? file)?  stopped,TResult Function( bool idle)?  ended,required TResult orElse(),}) {final _that = this;
switch (_that) {
case BrowserShareEvent_Opened() when opened != null:
return opened(_that.visitor,_that.ip,_that.browser,_that.system,_that.quantumSafe);case BrowserShareEvent_Started() when started != null:
return started(_that.visitor,_that.file,_that.sent,_that.size);case BrowserShareEvent_Progress() when progress != null:
return progress(_that.visitor,_that.file,_that.sent);case BrowserShareEvent_Finished() when finished != null:
return finished(_that.visitor,_that.file);case BrowserShareEvent_Stopped() when stopped != null:
return stopped(_that.visitor,_that.file);case BrowserShareEvent_Ended() when ended != null:
return ended(_that.idle);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( int visitor,  String ip,  String? browser,  String? system,  bool quantumSafe)  opened,required TResult Function( int visitor,  int? file,  BigInt sent,  BigInt size)  started,required TResult Function( int visitor,  int? file,  BigInt sent)  progress,required TResult Function( int visitor,  int? file)  finished,required TResult Function( int visitor,  int? file)  stopped,required TResult Function( bool idle)  ended,}) {final _that = this;
switch (_that) {
case BrowserShareEvent_Opened():
return opened(_that.visitor,_that.ip,_that.browser,_that.system,_that.quantumSafe);case BrowserShareEvent_Started():
return started(_that.visitor,_that.file,_that.sent,_that.size);case BrowserShareEvent_Progress():
return progress(_that.visitor,_that.file,_that.sent);case BrowserShareEvent_Finished():
return finished(_that.visitor,_that.file);case BrowserShareEvent_Stopped():
return stopped(_that.visitor,_that.file);case BrowserShareEvent_Ended():
return ended(_that.idle);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( int visitor,  String ip,  String? browser,  String? system,  bool quantumSafe)?  opened,TResult? Function( int visitor,  int? file,  BigInt sent,  BigInt size)?  started,TResult? Function( int visitor,  int? file,  BigInt sent)?  progress,TResult? Function( int visitor,  int? file)?  finished,TResult? Function( int visitor,  int? file)?  stopped,TResult? Function( bool idle)?  ended,}) {final _that = this;
switch (_that) {
case BrowserShareEvent_Opened() when opened != null:
return opened(_that.visitor,_that.ip,_that.browser,_that.system,_that.quantumSafe);case BrowserShareEvent_Started() when started != null:
return started(_that.visitor,_that.file,_that.sent,_that.size);case BrowserShareEvent_Progress() when progress != null:
return progress(_that.visitor,_that.file,_that.sent);case BrowserShareEvent_Finished() when finished != null:
return finished(_that.visitor,_that.file);case BrowserShareEvent_Stopped() when stopped != null:
return stopped(_that.visitor,_that.file);case BrowserShareEvent_Ended() when ended != null:
return ended(_that.idle);case _:
  return null;

}
}

}

/// @nodoc


class BrowserShareEvent_Opened extends BrowserShareEvent {
  const BrowserShareEvent_Opened({required this.visitor, required this.ip, this.browser, this.system, required this.quantumSafe}): super._();
  

/// A number for later events.
 final  int visitor;
/// Its address.
 final  String ip;
/// What browser it seems to be, such as "Safari". One of a few fixed names.
 final  String? browser;
/// What it seems to run on, such as "iPhone". One of a few fixed names.
 final  String? system;
/// Whether its connection also protects against a future quantum computer.
 final  bool quantumSafe;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BrowserShareEvent_OpenedCopyWith<BrowserShareEvent_Opened> get copyWith => _$BrowserShareEvent_OpenedCopyWithImpl<BrowserShareEvent_Opened>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is BrowserShareEvent_Opened&&(identical(other.visitor, visitor) || other.visitor == visitor)&&(identical(other.ip, ip) || other.ip == ip)&&(identical(other.browser, browser) || other.browser == browser)&&(identical(other.system, system) || other.system == system)&&(identical(other.quantumSafe, quantumSafe) || other.quantumSafe == quantumSafe));
}


@override
int get hashCode {
    return Object.hash(runtimeType,visitor,ip,browser,system,quantumSafe);
}

@override
String toString() {
    return 'BrowserShareEvent.opened(visitor: $visitor, ip: $ip, browser: $browser, system: $system, quantumSafe: $quantumSafe)';
}


}

/// @nodoc
abstract mixin class $BrowserShareEvent_OpenedCopyWith<$Res> implements $BrowserShareEventCopyWith<$Res> {
  factory $BrowserShareEvent_OpenedCopyWith(BrowserShareEvent_Opened value, $Res Function(BrowserShareEvent_Opened) _then) = _$BrowserShareEvent_OpenedCopyWithImpl;
@useResult
$Res call({
 int visitor, String ip, String? browser, String? system, bool quantumSafe
});




}
/// @nodoc
class _$BrowserShareEvent_OpenedCopyWithImpl<$Res>
    implements $BrowserShareEvent_OpenedCopyWith<$Res> {
  _$BrowserShareEvent_OpenedCopyWithImpl(this._self, this._then);

  final BrowserShareEvent_Opened _self;
  final $Res Function(BrowserShareEvent_Opened) _then;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? visitor = null,Object? ip = null,Object? browser = freezed,Object? system = freezed,Object? quantumSafe = null,}) {
  return _then(BrowserShareEvent_Opened(
visitor: null == visitor ? _self.visitor : visitor // ignore: cast_nullable_to_non_nullable
as int,ip: null == ip ? _self.ip : ip // ignore: cast_nullable_to_non_nullable
as String,browser: freezed == browser ? _self.browser : browser // ignore: cast_nullable_to_non_nullable
as String?,system: freezed == system ? _self.system : system // ignore: cast_nullable_to_non_nullable
as String?,quantumSafe: null == quantumSafe ? _self.quantumSafe : quantumSafe // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class BrowserShareEvent_Started extends BrowserShareEvent {
  const BrowserShareEvent_Started({required this.visitor, this.file, required this.sent, required this.size}): super._();
  

/// Who is downloading.
 final  int visitor;
/// Which file, by its place in the list, or `None` for all of them as a ZIP.
 final  int? file;
/// Bytes that were there already.
 final  BigInt sent;
/// Size of the file or ZIP.
 final  BigInt size;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BrowserShareEvent_StartedCopyWith<BrowserShareEvent_Started> get copyWith => _$BrowserShareEvent_StartedCopyWithImpl<BrowserShareEvent_Started>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is BrowserShareEvent_Started&&(identical(other.visitor, visitor) || other.visitor == visitor)&&(identical(other.file, file) || other.file == file)&&(identical(other.sent, sent) || other.sent == sent)&&(identical(other.size, size) || other.size == size));
}


@override
int get hashCode {
    return Object.hash(runtimeType,visitor,file,sent,size);
}

@override
String toString() {
    return 'BrowserShareEvent.started(visitor: $visitor, file: $file, sent: $sent, size: $size)';
}


}

/// @nodoc
abstract mixin class $BrowserShareEvent_StartedCopyWith<$Res> implements $BrowserShareEventCopyWith<$Res> {
  factory $BrowserShareEvent_StartedCopyWith(BrowserShareEvent_Started value, $Res Function(BrowserShareEvent_Started) _then) = _$BrowserShareEvent_StartedCopyWithImpl;
@useResult
$Res call({
 int visitor, int? file, BigInt sent, BigInt size
});




}
/// @nodoc
class _$BrowserShareEvent_StartedCopyWithImpl<$Res>
    implements $BrowserShareEvent_StartedCopyWith<$Res> {
  _$BrowserShareEvent_StartedCopyWithImpl(this._self, this._then);

  final BrowserShareEvent_Started _self;
  final $Res Function(BrowserShareEvent_Started) _then;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? visitor = null,Object? file = freezed,Object? sent = null,Object? size = null,}) {
  return _then(BrowserShareEvent_Started(
visitor: null == visitor ? _self.visitor : visitor // ignore: cast_nullable_to_non_nullable
as int,file: freezed == file ? _self.file : file // ignore: cast_nullable_to_non_nullable
as int?,sent: null == sent ? _self.sent : sent // ignore: cast_nullable_to_non_nullable
as BigInt,size: null == size ? _self.size : size // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class BrowserShareEvent_Progress extends BrowserShareEvent {
  const BrowserShareEvent_Progress({required this.visitor, this.file, required this.sent}): super._();
  

/// Who is downloading.
 final  int visitor;
/// Which file, or `None` for all.
 final  int? file;
/// Bytes sent so far.
 final  BigInt sent;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BrowserShareEvent_ProgressCopyWith<BrowserShareEvent_Progress> get copyWith => _$BrowserShareEvent_ProgressCopyWithImpl<BrowserShareEvent_Progress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is BrowserShareEvent_Progress&&(identical(other.visitor, visitor) || other.visitor == visitor)&&(identical(other.file, file) || other.file == file)&&(identical(other.sent, sent) || other.sent == sent));
}


@override
int get hashCode {
    return Object.hash(runtimeType,visitor,file,sent);
}

@override
String toString() {
    return 'BrowserShareEvent.progress(visitor: $visitor, file: $file, sent: $sent)';
}


}

/// @nodoc
abstract mixin class $BrowserShareEvent_ProgressCopyWith<$Res> implements $BrowserShareEventCopyWith<$Res> {
  factory $BrowserShareEvent_ProgressCopyWith(BrowserShareEvent_Progress value, $Res Function(BrowserShareEvent_Progress) _then) = _$BrowserShareEvent_ProgressCopyWithImpl;
@useResult
$Res call({
 int visitor, int? file, BigInt sent
});




}
/// @nodoc
class _$BrowserShareEvent_ProgressCopyWithImpl<$Res>
    implements $BrowserShareEvent_ProgressCopyWith<$Res> {
  _$BrowserShareEvent_ProgressCopyWithImpl(this._self, this._then);

  final BrowserShareEvent_Progress _self;
  final $Res Function(BrowserShareEvent_Progress) _then;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? visitor = null,Object? file = freezed,Object? sent = null,}) {
  return _then(BrowserShareEvent_Progress(
visitor: null == visitor ? _self.visitor : visitor // ignore: cast_nullable_to_non_nullable
as int,file: freezed == file ? _self.file : file // ignore: cast_nullable_to_non_nullable
as int?,sent: null == sent ? _self.sent : sent // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class BrowserShareEvent_Finished extends BrowserShareEvent {
  const BrowserShareEvent_Finished({required this.visitor, this.file}): super._();
  

/// Who was downloading.
 final  int visitor;
/// Which file, or `None` for all.
 final  int? file;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BrowserShareEvent_FinishedCopyWith<BrowserShareEvent_Finished> get copyWith => _$BrowserShareEvent_FinishedCopyWithImpl<BrowserShareEvent_Finished>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is BrowserShareEvent_Finished&&(identical(other.visitor, visitor) || other.visitor == visitor)&&(identical(other.file, file) || other.file == file));
}


@override
int get hashCode {
    return Object.hash(runtimeType,visitor,file);
}

@override
String toString() {
    return 'BrowserShareEvent.finished(visitor: $visitor, file: $file)';
}


}

/// @nodoc
abstract mixin class $BrowserShareEvent_FinishedCopyWith<$Res> implements $BrowserShareEventCopyWith<$Res> {
  factory $BrowserShareEvent_FinishedCopyWith(BrowserShareEvent_Finished value, $Res Function(BrowserShareEvent_Finished) _then) = _$BrowserShareEvent_FinishedCopyWithImpl;
@useResult
$Res call({
 int visitor, int? file
});




}
/// @nodoc
class _$BrowserShareEvent_FinishedCopyWithImpl<$Res>
    implements $BrowserShareEvent_FinishedCopyWith<$Res> {
  _$BrowserShareEvent_FinishedCopyWithImpl(this._self, this._then);

  final BrowserShareEvent_Finished _self;
  final $Res Function(BrowserShareEvent_Finished) _then;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? visitor = null,Object? file = freezed,}) {
  return _then(BrowserShareEvent_Finished(
visitor: null == visitor ? _self.visitor : visitor // ignore: cast_nullable_to_non_nullable
as int,file: freezed == file ? _self.file : file // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class BrowserShareEvent_Stopped extends BrowserShareEvent {
  const BrowserShareEvent_Stopped({required this.visitor, this.file}): super._();
  

/// Who was downloading.
 final  int visitor;
/// Which file, or `None` for all.
 final  int? file;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BrowserShareEvent_StoppedCopyWith<BrowserShareEvent_Stopped> get copyWith => _$BrowserShareEvent_StoppedCopyWithImpl<BrowserShareEvent_Stopped>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is BrowserShareEvent_Stopped&&(identical(other.visitor, visitor) || other.visitor == visitor)&&(identical(other.file, file) || other.file == file));
}


@override
int get hashCode {
    return Object.hash(runtimeType,visitor,file);
}

@override
String toString() {
    return 'BrowserShareEvent.stopped(visitor: $visitor, file: $file)';
}


}

/// @nodoc
abstract mixin class $BrowserShareEvent_StoppedCopyWith<$Res> implements $BrowserShareEventCopyWith<$Res> {
  factory $BrowserShareEvent_StoppedCopyWith(BrowserShareEvent_Stopped value, $Res Function(BrowserShareEvent_Stopped) _then) = _$BrowserShareEvent_StoppedCopyWithImpl;
@useResult
$Res call({
 int visitor, int? file
});




}
/// @nodoc
class _$BrowserShareEvent_StoppedCopyWithImpl<$Res>
    implements $BrowserShareEvent_StoppedCopyWith<$Res> {
  _$BrowserShareEvent_StoppedCopyWithImpl(this._self, this._then);

  final BrowserShareEvent_Stopped _self;
  final $Res Function(BrowserShareEvent_Stopped) _then;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? visitor = null,Object? file = freezed,}) {
  return _then(BrowserShareEvent_Stopped(
visitor: null == visitor ? _self.visitor : visitor // ignore: cast_nullable_to_non_nullable
as int,file: freezed == file ? _self.file : file // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class BrowserShareEvent_Ended extends BrowserShareEvent {
  const BrowserShareEvent_Ended({required this.idle}): super._();
  

/// Nobody had used it for half an hour. Otherwise it was stopped here.
 final  bool idle;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BrowserShareEvent_EndedCopyWith<BrowserShareEvent_Ended> get copyWith => _$BrowserShareEvent_EndedCopyWithImpl<BrowserShareEvent_Ended>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is BrowserShareEvent_Ended&&(identical(other.idle, idle) || other.idle == idle));
}


@override
int get hashCode {
    return Object.hash(runtimeType,idle);
}

@override
String toString() {
    return 'BrowserShareEvent.ended(idle: $idle)';
}


}

/// @nodoc
abstract mixin class $BrowserShareEvent_EndedCopyWith<$Res> implements $BrowserShareEventCopyWith<$Res> {
  factory $BrowserShareEvent_EndedCopyWith(BrowserShareEvent_Ended value, $Res Function(BrowserShareEvent_Ended) _then) = _$BrowserShareEvent_EndedCopyWithImpl;
@useResult
$Res call({
 bool idle
});




}
/// @nodoc
class _$BrowserShareEvent_EndedCopyWithImpl<$Res>
    implements $BrowserShareEvent_EndedCopyWith<$Res> {
  _$BrowserShareEvent_EndedCopyWithImpl(this._self, this._then);

  final BrowserShareEvent_Ended _self;
  final $Res Function(BrowserShareEvent_Ended) _then;

/// Create a copy of BrowserShareEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? idle = null,}) {
  return _then(BrowserShareEvent_Ended(
idle: null == idle ? _self.idle : idle // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

// dart format on
