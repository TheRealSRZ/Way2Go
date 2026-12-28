// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'types.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$NodeEvent {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'NodeEvent()';
}


}

/// @nodoc
class $NodeEventCopyWith<$Res>  {
$NodeEventCopyWith(NodeEvent _, $Res Function(NodeEvent) __);
}


/// Adds pattern-matching-related methods to [NodeEvent].
extension NodeEventPatterns on NodeEvent {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( NodeEvent_DeviceFound value)?  deviceFound,TResult Function( NodeEvent_DeviceLost value)?  deviceLost,TResult Function( NodeEvent_DeviceIncompatible value)?  deviceIncompatible,TResult Function( NodeEvent_IncomingVerifying value)?  incomingVerifying,TResult Function( NodeEvent_IncomingOffer value)?  incomingOffer,TResult Function( NodeEvent_IncomingText value)?  incomingText,TResult Function( NodeEvent_IncomingProgress value)?  incomingProgress,TResult Function( NodeEvent_FileReceived value)?  fileReceived,TResult Function( NodeEvent_IncomingInterrupted value)?  incomingInterrupted,TResult Function( NodeEvent_IncomingResumed value)?  incomingResumed,TResult Function( NodeEvent_FileFailed value)?  fileFailed,TResult Function( NodeEvent_IncomingFinished value)?  incomingFinished,TResult Function( NodeEvent_IncomingCancelled value)?  incomingCancelled,required TResult orElse(),}){
final _that = this;
switch (_that) {
case NodeEvent_DeviceFound() when deviceFound != null:
return deviceFound(_that);case NodeEvent_DeviceLost() when deviceLost != null:
return deviceLost(_that);case NodeEvent_DeviceIncompatible() when deviceIncompatible != null:
return deviceIncompatible(_that);case NodeEvent_IncomingVerifying() when incomingVerifying != null:
return incomingVerifying(_that);case NodeEvent_IncomingOffer() when incomingOffer != null:
return incomingOffer(_that);case NodeEvent_IncomingText() when incomingText != null:
return incomingText(_that);case NodeEvent_IncomingProgress() when incomingProgress != null:
return incomingProgress(_that);case NodeEvent_FileReceived() when fileReceived != null:
return fileReceived(_that);case NodeEvent_IncomingInterrupted() when incomingInterrupted != null:
return incomingInterrupted(_that);case NodeEvent_IncomingResumed() when incomingResumed != null:
return incomingResumed(_that);case NodeEvent_FileFailed() when fileFailed != null:
return fileFailed(_that);case NodeEvent_IncomingFinished() when incomingFinished != null:
return incomingFinished(_that);case NodeEvent_IncomingCancelled() when incomingCancelled != null:
return incomingCancelled(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( NodeEvent_DeviceFound value)  deviceFound,required TResult Function( NodeEvent_DeviceLost value)  deviceLost,required TResult Function( NodeEvent_DeviceIncompatible value)  deviceIncompatible,required TResult Function( NodeEvent_IncomingVerifying value)  incomingVerifying,required TResult Function( NodeEvent_IncomingOffer value)  incomingOffer,required TResult Function( NodeEvent_IncomingText value)  incomingText,required TResult Function( NodeEvent_IncomingProgress value)  incomingProgress,required TResult Function( NodeEvent_FileReceived value)  fileReceived,required TResult Function( NodeEvent_IncomingInterrupted value)  incomingInterrupted,required TResult Function( NodeEvent_IncomingResumed value)  incomingResumed,required TResult Function( NodeEvent_FileFailed value)  fileFailed,required TResult Function( NodeEvent_IncomingFinished value)  incomingFinished,required TResult Function( NodeEvent_IncomingCancelled value)  incomingCancelled,}){
final _that = this;
switch (_that) {
case NodeEvent_DeviceFound():
return deviceFound(_that);case NodeEvent_DeviceLost():
return deviceLost(_that);case NodeEvent_DeviceIncompatible():
return deviceIncompatible(_that);case NodeEvent_IncomingVerifying():
return incomingVerifying(_that);case NodeEvent_IncomingOffer():
return incomingOffer(_that);case NodeEvent_IncomingText():
return incomingText(_that);case NodeEvent_IncomingProgress():
return incomingProgress(_that);case NodeEvent_FileReceived():
return fileReceived(_that);case NodeEvent_IncomingInterrupted():
return incomingInterrupted(_that);case NodeEvent_IncomingResumed():
return incomingResumed(_that);case NodeEvent_FileFailed():
return fileFailed(_that);case NodeEvent_IncomingFinished():
return incomingFinished(_that);case NodeEvent_IncomingCancelled():
return incomingCancelled(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( NodeEvent_DeviceFound value)?  deviceFound,TResult? Function( NodeEvent_DeviceLost value)?  deviceLost,TResult? Function( NodeEvent_DeviceIncompatible value)?  deviceIncompatible,TResult? Function( NodeEvent_IncomingVerifying value)?  incomingVerifying,TResult? Function( NodeEvent_IncomingOffer value)?  incomingOffer,TResult? Function( NodeEvent_IncomingText value)?  incomingText,TResult? Function( NodeEvent_IncomingProgress value)?  incomingProgress,TResult? Function( NodeEvent_FileReceived value)?  fileReceived,TResult? Function( NodeEvent_IncomingInterrupted value)?  incomingInterrupted,TResult? Function( NodeEvent_IncomingResumed value)?  incomingResumed,TResult? Function( NodeEvent_FileFailed value)?  fileFailed,TResult? Function( NodeEvent_IncomingFinished value)?  incomingFinished,TResult? Function( NodeEvent_IncomingCancelled value)?  incomingCancelled,}){
final _that = this;
switch (_that) {
case NodeEvent_DeviceFound() when deviceFound != null:
return deviceFound(_that);case NodeEvent_DeviceLost() when deviceLost != null:
return deviceLost(_that);case NodeEvent_DeviceIncompatible() when deviceIncompatible != null:
return deviceIncompatible(_that);case NodeEvent_IncomingVerifying() when incomingVerifying != null:
return incomingVerifying(_that);case NodeEvent_IncomingOffer() when incomingOffer != null:
return incomingOffer(_that);case NodeEvent_IncomingText() when incomingText != null:
return incomingText(_that);case NodeEvent_IncomingProgress() when incomingProgress != null:
return incomingProgress(_that);case NodeEvent_FileReceived() when fileReceived != null:
return fileReceived(_that);case NodeEvent_IncomingInterrupted() when incomingInterrupted != null:
return incomingInterrupted(_that);case NodeEvent_IncomingResumed() when incomingResumed != null:
return incomingResumed(_that);case NodeEvent_FileFailed() when fileFailed != null:
return fileFailed(_that);case NodeEvent_IncomingFinished() when incomingFinished != null:
return incomingFinished(_that);case NodeEvent_IncomingCancelled() when incomingCancelled != null:
return incomingCancelled(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( NearbyDevice device)?  deviceFound,TResult Function( String fingerprint)?  deviceLost,TResult Function( String ip,  String name,  int version)?  deviceIncompatible,TResult Function( String session,  String fingerprint,  String senderName,  DeviceKind senderKind,  String verificationCode)?  incomingVerifying,TResult Function( String session,  String fingerprint,  String senderName,  DeviceKind senderKind,  String verificationCode,  List<TransferFile> files,  BigInt totalSize,  bool enoughSpace,  bool ampleSpace,  int? textChars)?  incomingOffer,TResult Function( String session,  ReceivedText text)?  incomingText,TResult Function( String session,  String fileId,  BigInt received,  BigInt size)?  incomingProgress,TResult Function( String session,  String fileId,  String path,  bool alreadyThere)?  fileReceived,TResult Function( String session,  String fileId)?  incomingInterrupted,TResult Function( String session,  String fileId)?  incomingResumed,TResult Function( String session,  String fileId,  String error)?  fileFailed,TResult Function( String session)?  incomingFinished,TResult Function( String session,  bool byPeer)?  incomingCancelled,required TResult orElse(),}) {final _that = this;
switch (_that) {
case NodeEvent_DeviceFound() when deviceFound != null:
return deviceFound(_that.device);case NodeEvent_DeviceLost() when deviceLost != null:
return deviceLost(_that.fingerprint);case NodeEvent_DeviceIncompatible() when deviceIncompatible != null:
return deviceIncompatible(_that.ip,_that.name,_that.version);case NodeEvent_IncomingVerifying() when incomingVerifying != null:
return incomingVerifying(_that.session,_that.fingerprint,_that.senderName,_that.senderKind,_that.verificationCode);case NodeEvent_IncomingOffer() when incomingOffer != null:
return incomingOffer(_that.session,_that.fingerprint,_that.senderName,_that.senderKind,_that.verificationCode,_that.files,_that.totalSize,_that.enoughSpace,_that.ampleSpace,_that.textChars);case NodeEvent_IncomingText() when incomingText != null:
return incomingText(_that.session,_that.text);case NodeEvent_IncomingProgress() when incomingProgress != null:
return incomingProgress(_that.session,_that.fileId,_that.received,_that.size);case NodeEvent_FileReceived() when fileReceived != null:
return fileReceived(_that.session,_that.fileId,_that.path,_that.alreadyThere);case NodeEvent_IncomingInterrupted() when incomingInterrupted != null:
return incomingInterrupted(_that.session,_that.fileId);case NodeEvent_IncomingResumed() when incomingResumed != null:
return incomingResumed(_that.session,_that.fileId);case NodeEvent_FileFailed() when fileFailed != null:
return fileFailed(_that.session,_that.fileId,_that.error);case NodeEvent_IncomingFinished() when incomingFinished != null:
return incomingFinished(_that.session);case NodeEvent_IncomingCancelled() when incomingCancelled != null:
return incomingCancelled(_that.session,_that.byPeer);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( NearbyDevice device)  deviceFound,required TResult Function( String fingerprint)  deviceLost,required TResult Function( String ip,  String name,  int version)  deviceIncompatible,required TResult Function( String session,  String fingerprint,  String senderName,  DeviceKind senderKind,  String verificationCode)  incomingVerifying,required TResult Function( String session,  String fingerprint,  String senderName,  DeviceKind senderKind,  String verificationCode,  List<TransferFile> files,  BigInt totalSize,  bool enoughSpace,  bool ampleSpace,  int? textChars)  incomingOffer,required TResult Function( String session,  ReceivedText text)  incomingText,required TResult Function( String session,  String fileId,  BigInt received,  BigInt size)  incomingProgress,required TResult Function( String session,  String fileId,  String path,  bool alreadyThere)  fileReceived,required TResult Function( String session,  String fileId)  incomingInterrupted,required TResult Function( String session,  String fileId)  incomingResumed,required TResult Function( String session,  String fileId,  String error)  fileFailed,required TResult Function( String session)  incomingFinished,required TResult Function( String session,  bool byPeer)  incomingCancelled,}) {final _that = this;
switch (_that) {
case NodeEvent_DeviceFound():
return deviceFound(_that.device);case NodeEvent_DeviceLost():
return deviceLost(_that.fingerprint);case NodeEvent_DeviceIncompatible():
return deviceIncompatible(_that.ip,_that.name,_that.version);case NodeEvent_IncomingVerifying():
return incomingVerifying(_that.session,_that.fingerprint,_that.senderName,_that.senderKind,_that.verificationCode);case NodeEvent_IncomingOffer():
return incomingOffer(_that.session,_that.fingerprint,_that.senderName,_that.senderKind,_that.verificationCode,_that.files,_that.totalSize,_that.enoughSpace,_that.ampleSpace,_that.textChars);case NodeEvent_IncomingText():
return incomingText(_that.session,_that.text);case NodeEvent_IncomingProgress():
return incomingProgress(_that.session,_that.fileId,_that.received,_that.size);case NodeEvent_FileReceived():
return fileReceived(_that.session,_that.fileId,_that.path,_that.alreadyThere);case NodeEvent_IncomingInterrupted():
return incomingInterrupted(_that.session,_that.fileId);case NodeEvent_IncomingResumed():
return incomingResumed(_that.session,_that.fileId);case NodeEvent_FileFailed():
return fileFailed(_that.session,_that.fileId,_that.error);case NodeEvent_IncomingFinished():
return incomingFinished(_that.session);case NodeEvent_IncomingCancelled():
return incomingCancelled(_that.session,_that.byPeer);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( NearbyDevice device)?  deviceFound,TResult? Function( String fingerprint)?  deviceLost,TResult? Function( String ip,  String name,  int version)?  deviceIncompatible,TResult? Function( String session,  String fingerprint,  String senderName,  DeviceKind senderKind,  String verificationCode)?  incomingVerifying,TResult? Function( String session,  String fingerprint,  String senderName,  DeviceKind senderKind,  String verificationCode,  List<TransferFile> files,  BigInt totalSize,  bool enoughSpace,  bool ampleSpace,  int? textChars)?  incomingOffer,TResult? Function( String session,  ReceivedText text)?  incomingText,TResult? Function( String session,  String fileId,  BigInt received,  BigInt size)?  incomingProgress,TResult? Function( String session,  String fileId,  String path,  bool alreadyThere)?  fileReceived,TResult? Function( String session,  String fileId)?  incomingInterrupted,TResult? Function( String session,  String fileId)?  incomingResumed,TResult? Function( String session,  String fileId,  String error)?  fileFailed,TResult? Function( String session)?  incomingFinished,TResult? Function( String session,  bool byPeer)?  incomingCancelled,}) {final _that = this;
switch (_that) {
case NodeEvent_DeviceFound() when deviceFound != null:
return deviceFound(_that.device);case NodeEvent_DeviceLost() when deviceLost != null:
return deviceLost(_that.fingerprint);case NodeEvent_DeviceIncompatible() when deviceIncompatible != null:
return deviceIncompatible(_that.ip,_that.name,_that.version);case NodeEvent_IncomingVerifying() when incomingVerifying != null:
return incomingVerifying(_that.session,_that.fingerprint,_that.senderName,_that.senderKind,_that.verificationCode);case NodeEvent_IncomingOffer() when incomingOffer != null:
return incomingOffer(_that.session,_that.fingerprint,_that.senderName,_that.senderKind,_that.verificationCode,_that.files,_that.totalSize,_that.enoughSpace,_that.ampleSpace,_that.textChars);case NodeEvent_IncomingText() when incomingText != null:
return incomingText(_that.session,_that.text);case NodeEvent_IncomingProgress() when incomingProgress != null:
return incomingProgress(_that.session,_that.fileId,_that.received,_that.size);case NodeEvent_FileReceived() when fileReceived != null:
return fileReceived(_that.session,_that.fileId,_that.path,_that.alreadyThere);case NodeEvent_IncomingInterrupted() when incomingInterrupted != null:
return incomingInterrupted(_that.session,_that.fileId);case NodeEvent_IncomingResumed() when incomingResumed != null:
return incomingResumed(_that.session,_that.fileId);case NodeEvent_FileFailed() when fileFailed != null:
return fileFailed(_that.session,_that.fileId,_that.error);case NodeEvent_IncomingFinished() when incomingFinished != null:
return incomingFinished(_that.session);case NodeEvent_IncomingCancelled() when incomingCancelled != null:
return incomingCancelled(_that.session,_that.byPeer);case _:
  return null;

}
}

}

/// @nodoc


class NodeEvent_DeviceFound extends NodeEvent {
  const NodeEvent_DeviceFound({required this.device}): super._();
  

/// The device.
 final  NearbyDevice device;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_DeviceFoundCopyWith<NodeEvent_DeviceFound> get copyWith => _$NodeEvent_DeviceFoundCopyWithImpl<NodeEvent_DeviceFound>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_DeviceFound&&(identical(other.device, device) || other.device == device));
}


@override
int get hashCode {
    return Object.hash(runtimeType,device);
}

@override
String toString() {
    return 'NodeEvent.deviceFound(device: $device)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_DeviceFoundCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_DeviceFoundCopyWith(NodeEvent_DeviceFound value, $Res Function(NodeEvent_DeviceFound) _then) = _$NodeEvent_DeviceFoundCopyWithImpl;
@useResult
$Res call({
 NearbyDevice device
});




}
/// @nodoc
class _$NodeEvent_DeviceFoundCopyWithImpl<$Res>
    implements $NodeEvent_DeviceFoundCopyWith<$Res> {
  _$NodeEvent_DeviceFoundCopyWithImpl(this._self, this._then);

  final NodeEvent_DeviceFound _self;
  final $Res Function(NodeEvent_DeviceFound) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? device = null,}) {
  return _then(NodeEvent_DeviceFound(
device: null == device ? _self.device : device // ignore: cast_nullable_to_non_nullable
as NearbyDevice,
  ));
}


}

/// @nodoc


class NodeEvent_DeviceLost extends NodeEvent {
  const NodeEvent_DeviceLost({required this.fingerprint}): super._();
  

/// Its fingerprint.
 final  String fingerprint;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_DeviceLostCopyWith<NodeEvent_DeviceLost> get copyWith => _$NodeEvent_DeviceLostCopyWithImpl<NodeEvent_DeviceLost>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_DeviceLost&&(identical(other.fingerprint, fingerprint) || other.fingerprint == fingerprint));
}


@override
int get hashCode {
    return Object.hash(runtimeType,fingerprint);
}

@override
String toString() {
    return 'NodeEvent.deviceLost(fingerprint: $fingerprint)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_DeviceLostCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_DeviceLostCopyWith(NodeEvent_DeviceLost value, $Res Function(NodeEvent_DeviceLost) _then) = _$NodeEvent_DeviceLostCopyWithImpl;
@useResult
$Res call({
 String fingerprint
});




}
/// @nodoc
class _$NodeEvent_DeviceLostCopyWithImpl<$Res>
    implements $NodeEvent_DeviceLostCopyWith<$Res> {
  _$NodeEvent_DeviceLostCopyWithImpl(this._self, this._then);

  final NodeEvent_DeviceLost _self;
  final $Res Function(NodeEvent_DeviceLost) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? fingerprint = null,}) {
  return _then(NodeEvent_DeviceLost(
fingerprint: null == fingerprint ? _self.fingerprint : fingerprint // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NodeEvent_DeviceIncompatible extends NodeEvent {
  const NodeEvent_DeviceIncompatible({required this.ip, required this.name, required this.version}): super._();
  

/// Where it is.
 final  String ip;
/// The name it gave.
 final  String name;
/// Its protocol version.
 final  int version;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_DeviceIncompatibleCopyWith<NodeEvent_DeviceIncompatible> get copyWith => _$NodeEvent_DeviceIncompatibleCopyWithImpl<NodeEvent_DeviceIncompatible>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_DeviceIncompatible&&(identical(other.ip, ip) || other.ip == ip)&&(identical(other.name, name) || other.name == name)&&(identical(other.version, version) || other.version == version));
}


@override
int get hashCode {
    return Object.hash(runtimeType,ip,name,version);
}

@override
String toString() {
    return 'NodeEvent.deviceIncompatible(ip: $ip, name: $name, version: $version)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_DeviceIncompatibleCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_DeviceIncompatibleCopyWith(NodeEvent_DeviceIncompatible value, $Res Function(NodeEvent_DeviceIncompatible) _then) = _$NodeEvent_DeviceIncompatibleCopyWithImpl;
@useResult
$Res call({
 String ip, String name, int version
});




}
/// @nodoc
class _$NodeEvent_DeviceIncompatibleCopyWithImpl<$Res>
    implements $NodeEvent_DeviceIncompatibleCopyWith<$Res> {
  _$NodeEvent_DeviceIncompatibleCopyWithImpl(this._self, this._then);

  final NodeEvent_DeviceIncompatible _self;
  final $Res Function(NodeEvent_DeviceIncompatible) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? ip = null,Object? name = null,Object? version = null,}) {
  return _then(NodeEvent_DeviceIncompatible(
ip: null == ip ? _self.ip : ip // ignore: cast_nullable_to_non_nullable
as String,name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,version: null == version ? _self.version : version // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingVerifying extends NodeEvent {
  const NodeEvent_IncomingVerifying({required this.session, required this.fingerprint, required this.senderName, required this.senderKind, required this.verificationCode}): super._();
  

/// Session id.
 final  String session;
/// The sender's proven fingerprint.
 final  String fingerprint;
/// Name the sender gave.
 final  String senderName;
/// Kind of device the sender says it is.
 final  DeviceKind senderKind;
/// The code both screens show.
 final  String verificationCode;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingVerifyingCopyWith<NodeEvent_IncomingVerifying> get copyWith => _$NodeEvent_IncomingVerifyingCopyWithImpl<NodeEvent_IncomingVerifying>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingVerifying&&(identical(other.session, session) || other.session == session)&&(identical(other.fingerprint, fingerprint) || other.fingerprint == fingerprint)&&(identical(other.senderName, senderName) || other.senderName == senderName)&&(identical(other.senderKind, senderKind) || other.senderKind == senderKind)&&(identical(other.verificationCode, verificationCode) || other.verificationCode == verificationCode));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,fingerprint,senderName,senderKind,verificationCode);
}

@override
String toString() {
    return 'NodeEvent.incomingVerifying(session: $session, fingerprint: $fingerprint, senderName: $senderName, senderKind: $senderKind, verificationCode: $verificationCode)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingVerifyingCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingVerifyingCopyWith(NodeEvent_IncomingVerifying value, $Res Function(NodeEvent_IncomingVerifying) _then) = _$NodeEvent_IncomingVerifyingCopyWithImpl;
@useResult
$Res call({
 String session, String fingerprint, String senderName, DeviceKind senderKind, String verificationCode
});




}
/// @nodoc
class _$NodeEvent_IncomingVerifyingCopyWithImpl<$Res>
    implements $NodeEvent_IncomingVerifyingCopyWith<$Res> {
  _$NodeEvent_IncomingVerifyingCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingVerifying _self;
  final $Res Function(NodeEvent_IncomingVerifying) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? fingerprint = null,Object? senderName = null,Object? senderKind = null,Object? verificationCode = null,}) {
  return _then(NodeEvent_IncomingVerifying(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,fingerprint: null == fingerprint ? _self.fingerprint : fingerprint // ignore: cast_nullable_to_non_nullable
as String,senderName: null == senderName ? _self.senderName : senderName // ignore: cast_nullable_to_non_nullable
as String,senderKind: null == senderKind ? _self.senderKind : senderKind // ignore: cast_nullable_to_non_nullable
as DeviceKind,verificationCode: null == verificationCode ? _self.verificationCode : verificationCode // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingOffer extends NodeEvent {
  const NodeEvent_IncomingOffer({required this.session, required this.fingerprint, required this.senderName, required this.senderKind, required this.verificationCode, required  List<TransferFile> files, required this.totalSize, required this.enoughSpace, required this.ampleSpace, this.textChars}): _files = files,super._();
  

/// Session id.
 final  String session;
/// The sender's proven fingerprint.
 final  String fingerprint;
/// Name the sender gave.
 final  String senderName;
/// Kind of device the sender says it is.
 final  DeviceKind senderKind;
/// The code both screens show.
 final  String verificationCode;
/// The files on offer.
 final  List<TransferFile> _files;
/// The files on offer.
 List<TransferFile> get files {
  if (_files is EqualUnmodifiableListView) return _files;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_files);
}

/// Sum of the file sizes.
 final  BigInt totalSize;
/// Whether the save folder has room for the files. If not, the offer can only be
/// declined, which tells the sender why.
 final  bool enoughSpace;
/// Whether plenty of room is left after the files. If not, only the user may accept.
 final  bool ampleSpace;
/// If text is on offer, how many characters it has; there are no files then. The text
/// itself comes with `IncomingText`, once the user has accepted.
 final  int? textChars;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingOfferCopyWith<NodeEvent_IncomingOffer> get copyWith => _$NodeEvent_IncomingOfferCopyWithImpl<NodeEvent_IncomingOffer>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingOffer&&(identical(other.session, session) || other.session == session)&&(identical(other.fingerprint, fingerprint) || other.fingerprint == fingerprint)&&(identical(other.senderName, senderName) || other.senderName == senderName)&&(identical(other.senderKind, senderKind) || other.senderKind == senderKind)&&(identical(other.verificationCode, verificationCode) || other.verificationCode == verificationCode)&&const DeepCollectionEquality().equals(other.files, _files)&&(identical(other.totalSize, totalSize) || other.totalSize == totalSize)&&(identical(other.enoughSpace, enoughSpace) || other.enoughSpace == enoughSpace)&&(identical(other.ampleSpace, ampleSpace) || other.ampleSpace == ampleSpace)&&(identical(other.textChars, textChars) || other.textChars == textChars));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,fingerprint,senderName,senderKind,verificationCode,const DeepCollectionEquality().hash(_files),totalSize,enoughSpace,ampleSpace,textChars);
}

@override
String toString() {
    return 'NodeEvent.incomingOffer(session: $session, fingerprint: $fingerprint, senderName: $senderName, senderKind: $senderKind, verificationCode: $verificationCode, files: $files, totalSize: $totalSize, enoughSpace: $enoughSpace, ampleSpace: $ampleSpace, textChars: $textChars)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingOfferCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingOfferCopyWith(NodeEvent_IncomingOffer value, $Res Function(NodeEvent_IncomingOffer) _then) = _$NodeEvent_IncomingOfferCopyWithImpl;
@useResult
$Res call({
 String session, String fingerprint, String senderName, DeviceKind senderKind, String verificationCode, List<TransferFile> files, BigInt totalSize, bool enoughSpace, bool ampleSpace, int? textChars
});




}
/// @nodoc
class _$NodeEvent_IncomingOfferCopyWithImpl<$Res>
    implements $NodeEvent_IncomingOfferCopyWith<$Res> {
  _$NodeEvent_IncomingOfferCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingOffer _self;
  final $Res Function(NodeEvent_IncomingOffer) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? fingerprint = null,Object? senderName = null,Object? senderKind = null,Object? verificationCode = null,Object? files = null,Object? totalSize = null,Object? enoughSpace = null,Object? ampleSpace = null,Object? textChars = freezed,}) {
  return _then(NodeEvent_IncomingOffer(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,fingerprint: null == fingerprint ? _self.fingerprint : fingerprint // ignore: cast_nullable_to_non_nullable
as String,senderName: null == senderName ? _self.senderName : senderName // ignore: cast_nullable_to_non_nullable
as String,senderKind: null == senderKind ? _self.senderKind : senderKind // ignore: cast_nullable_to_non_nullable
as DeviceKind,verificationCode: null == verificationCode ? _self.verificationCode : verificationCode // ignore: cast_nullable_to_non_nullable
as String,files: null == files ? _self._files : files // ignore: cast_nullable_to_non_nullable
as List<TransferFile>,totalSize: null == totalSize ? _self.totalSize : totalSize // ignore: cast_nullable_to_non_nullable
as BigInt,enoughSpace: null == enoughSpace ? _self.enoughSpace : enoughSpace // ignore: cast_nullable_to_non_nullable
as bool,ampleSpace: null == ampleSpace ? _self.ampleSpace : ampleSpace // ignore: cast_nullable_to_non_nullable
as bool,textChars: freezed == textChars ? _self.textChars : textChars // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingText extends NodeEvent {
  const NodeEvent_IncomingText({required this.session, required this.text}): super._();
  

/// Session id.
 final  String session;
/// The text, ready to show.
 final  ReceivedText text;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingTextCopyWith<NodeEvent_IncomingText> get copyWith => _$NodeEvent_IncomingTextCopyWithImpl<NodeEvent_IncomingText>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingText&&(identical(other.session, session) || other.session == session)&&(identical(other.text, text) || other.text == text));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,text);
}

@override
String toString() {
    return 'NodeEvent.incomingText(session: $session, text: $text)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingTextCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingTextCopyWith(NodeEvent_IncomingText value, $Res Function(NodeEvent_IncomingText) _then) = _$NodeEvent_IncomingTextCopyWithImpl;
@useResult
$Res call({
 String session, ReceivedText text
});




}
/// @nodoc
class _$NodeEvent_IncomingTextCopyWithImpl<$Res>
    implements $NodeEvent_IncomingTextCopyWith<$Res> {
  _$NodeEvent_IncomingTextCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingText _self;
  final $Res Function(NodeEvent_IncomingText) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? text = null,}) {
  return _then(NodeEvent_IncomingText(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,text: null == text ? _self.text : text // ignore: cast_nullable_to_non_nullable
as ReceivedText,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingProgress extends NodeEvent {
  const NodeEvent_IncomingProgress({required this.session, required this.fileId, required this.received, required this.size}): super._();
  

/// Session id.
 final  String session;
/// File id.
 final  String fileId;
/// Bytes so far.
 final  BigInt received;
/// File size.
 final  BigInt size;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingProgressCopyWith<NodeEvent_IncomingProgress> get copyWith => _$NodeEvent_IncomingProgressCopyWithImpl<NodeEvent_IncomingProgress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingProgress&&(identical(other.session, session) || other.session == session)&&(identical(other.fileId, fileId) || other.fileId == fileId)&&(identical(other.received, received) || other.received == received)&&(identical(other.size, size) || other.size == size));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,fileId,received,size);
}

@override
String toString() {
    return 'NodeEvent.incomingProgress(session: $session, fileId: $fileId, received: $received, size: $size)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingProgressCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingProgressCopyWith(NodeEvent_IncomingProgress value, $Res Function(NodeEvent_IncomingProgress) _then) = _$NodeEvent_IncomingProgressCopyWithImpl;
@useResult
$Res call({
 String session, String fileId, BigInt received, BigInt size
});




}
/// @nodoc
class _$NodeEvent_IncomingProgressCopyWithImpl<$Res>
    implements $NodeEvent_IncomingProgressCopyWith<$Res> {
  _$NodeEvent_IncomingProgressCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingProgress _self;
  final $Res Function(NodeEvent_IncomingProgress) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? fileId = null,Object? received = null,Object? size = null,}) {
  return _then(NodeEvent_IncomingProgress(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,received: null == received ? _self.received : received // ignore: cast_nullable_to_non_nullable
as BigInt,size: null == size ? _self.size : size // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class NodeEvent_FileReceived extends NodeEvent {
  const NodeEvent_FileReceived({required this.session, required this.fileId, required this.path, required this.alreadyThere}): super._();
  

/// Session id.
 final  String session;
/// File id.
 final  String fileId;
/// Where it was saved.
 final  String path;
/// This device had the very same file under that name already, so there is no second
/// copy, and its bytes may not have been sent at all.
 final  bool alreadyThere;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_FileReceivedCopyWith<NodeEvent_FileReceived> get copyWith => _$NodeEvent_FileReceivedCopyWithImpl<NodeEvent_FileReceived>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_FileReceived&&(identical(other.session, session) || other.session == session)&&(identical(other.fileId, fileId) || other.fileId == fileId)&&(identical(other.path, path) || other.path == path)&&(identical(other.alreadyThere, alreadyThere) || other.alreadyThere == alreadyThere));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,fileId,path,alreadyThere);
}

@override
String toString() {
    return 'NodeEvent.fileReceived(session: $session, fileId: $fileId, path: $path, alreadyThere: $alreadyThere)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_FileReceivedCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_FileReceivedCopyWith(NodeEvent_FileReceived value, $Res Function(NodeEvent_FileReceived) _then) = _$NodeEvent_FileReceivedCopyWithImpl;
@useResult
$Res call({
 String session, String fileId, String path, bool alreadyThere
});




}
/// @nodoc
class _$NodeEvent_FileReceivedCopyWithImpl<$Res>
    implements $NodeEvent_FileReceivedCopyWith<$Res> {
  _$NodeEvent_FileReceivedCopyWithImpl(this._self, this._then);

  final NodeEvent_FileReceived _self;
  final $Res Function(NodeEvent_FileReceived) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? fileId = null,Object? path = null,Object? alreadyThere = null,}) {
  return _then(NodeEvent_FileReceived(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,path: null == path ? _self.path : path // ignore: cast_nullable_to_non_nullable
as String,alreadyThere: null == alreadyThere ? _self.alreadyThere : alreadyThere // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingInterrupted extends NodeEvent {
  const NodeEvent_IncomingInterrupted({required this.session, required this.fileId}): super._();
  

/// Session id.
 final  String session;
/// File id.
 final  String fileId;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingInterruptedCopyWith<NodeEvent_IncomingInterrupted> get copyWith => _$NodeEvent_IncomingInterruptedCopyWithImpl<NodeEvent_IncomingInterrupted>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingInterrupted&&(identical(other.session, session) || other.session == session)&&(identical(other.fileId, fileId) || other.fileId == fileId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,fileId);
}

@override
String toString() {
    return 'NodeEvent.incomingInterrupted(session: $session, fileId: $fileId)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingInterruptedCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingInterruptedCopyWith(NodeEvent_IncomingInterrupted value, $Res Function(NodeEvent_IncomingInterrupted) _then) = _$NodeEvent_IncomingInterruptedCopyWithImpl;
@useResult
$Res call({
 String session, String fileId
});




}
/// @nodoc
class _$NodeEvent_IncomingInterruptedCopyWithImpl<$Res>
    implements $NodeEvent_IncomingInterruptedCopyWith<$Res> {
  _$NodeEvent_IncomingInterruptedCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingInterrupted _self;
  final $Res Function(NodeEvent_IncomingInterrupted) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? fileId = null,}) {
  return _then(NodeEvent_IncomingInterrupted(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingResumed extends NodeEvent {
  const NodeEvent_IncomingResumed({required this.session, required this.fileId}): super._();
  

/// Session id.
 final  String session;
/// File id.
 final  String fileId;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingResumedCopyWith<NodeEvent_IncomingResumed> get copyWith => _$NodeEvent_IncomingResumedCopyWithImpl<NodeEvent_IncomingResumed>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingResumed&&(identical(other.session, session) || other.session == session)&&(identical(other.fileId, fileId) || other.fileId == fileId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,fileId);
}

@override
String toString() {
    return 'NodeEvent.incomingResumed(session: $session, fileId: $fileId)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingResumedCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingResumedCopyWith(NodeEvent_IncomingResumed value, $Res Function(NodeEvent_IncomingResumed) _then) = _$NodeEvent_IncomingResumedCopyWithImpl;
@useResult
$Res call({
 String session, String fileId
});




}
/// @nodoc
class _$NodeEvent_IncomingResumedCopyWithImpl<$Res>
    implements $NodeEvent_IncomingResumedCopyWith<$Res> {
  _$NodeEvent_IncomingResumedCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingResumed _self;
  final $Res Function(NodeEvent_IncomingResumed) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? fileId = null,}) {
  return _then(NodeEvent_IncomingResumed(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NodeEvent_FileFailed extends NodeEvent {
  const NodeEvent_FileFailed({required this.session, required this.fileId, required this.error}): super._();
  

/// Session id.
 final  String session;
/// File id.
 final  String fileId;
/// What went wrong.
 final  String error;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_FileFailedCopyWith<NodeEvent_FileFailed> get copyWith => _$NodeEvent_FileFailedCopyWithImpl<NodeEvent_FileFailed>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_FileFailed&&(identical(other.session, session) || other.session == session)&&(identical(other.fileId, fileId) || other.fileId == fileId)&&(identical(other.error, error) || other.error == error));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,fileId,error);
}

@override
String toString() {
    return 'NodeEvent.fileFailed(session: $session, fileId: $fileId, error: $error)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_FileFailedCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_FileFailedCopyWith(NodeEvent_FileFailed value, $Res Function(NodeEvent_FileFailed) _then) = _$NodeEvent_FileFailedCopyWithImpl;
@useResult
$Res call({
 String session, String fileId, String error
});




}
/// @nodoc
class _$NodeEvent_FileFailedCopyWithImpl<$Res>
    implements $NodeEvent_FileFailedCopyWith<$Res> {
  _$NodeEvent_FileFailedCopyWithImpl(this._self, this._then);

  final NodeEvent_FileFailed _self;
  final $Res Function(NodeEvent_FileFailed) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? fileId = null,Object? error = null,}) {
  return _then(NodeEvent_FileFailed(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,error: null == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingFinished extends NodeEvent {
  const NodeEvent_IncomingFinished({required this.session}): super._();
  

/// Session id.
 final  String session;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingFinishedCopyWith<NodeEvent_IncomingFinished> get copyWith => _$NodeEvent_IncomingFinishedCopyWithImpl<NodeEvent_IncomingFinished>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingFinished&&(identical(other.session, session) || other.session == session));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session);
}

@override
String toString() {
    return 'NodeEvent.incomingFinished(session: $session)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingFinishedCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingFinishedCopyWith(NodeEvent_IncomingFinished value, $Res Function(NodeEvent_IncomingFinished) _then) = _$NodeEvent_IncomingFinishedCopyWithImpl;
@useResult
$Res call({
 String session
});




}
/// @nodoc
class _$NodeEvent_IncomingFinishedCopyWithImpl<$Res>
    implements $NodeEvent_IncomingFinishedCopyWith<$Res> {
  _$NodeEvent_IncomingFinishedCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingFinished _self;
  final $Res Function(NodeEvent_IncomingFinished) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,}) {
  return _then(NodeEvent_IncomingFinished(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class NodeEvent_IncomingCancelled extends NodeEvent {
  const NodeEvent_IncomingCancelled({required this.session, required this.byPeer}): super._();
  

/// Session id.
 final  String session;
/// `true` if the sender cancelled or went away.
 final  bool byPeer;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$NodeEvent_IncomingCancelledCopyWith<NodeEvent_IncomingCancelled> get copyWith => _$NodeEvent_IncomingCancelledCopyWithImpl<NodeEvent_IncomingCancelled>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is NodeEvent_IncomingCancelled&&(identical(other.session, session) || other.session == session)&&(identical(other.byPeer, byPeer) || other.byPeer == byPeer));
}


@override
int get hashCode {
    return Object.hash(runtimeType,session,byPeer);
}

@override
String toString() {
    return 'NodeEvent.incomingCancelled(session: $session, byPeer: $byPeer)';
}


}

/// @nodoc
abstract mixin class $NodeEvent_IncomingCancelledCopyWith<$Res> implements $NodeEventCopyWith<$Res> {
  factory $NodeEvent_IncomingCancelledCopyWith(NodeEvent_IncomingCancelled value, $Res Function(NodeEvent_IncomingCancelled) _then) = _$NodeEvent_IncomingCancelledCopyWithImpl;
@useResult
$Res call({
 String session, bool byPeer
});




}
/// @nodoc
class _$NodeEvent_IncomingCancelledCopyWithImpl<$Res>
    implements $NodeEvent_IncomingCancelledCopyWith<$Res> {
  _$NodeEvent_IncomingCancelledCopyWithImpl(this._self, this._then);

  final NodeEvent_IncomingCancelled _self;
  final $Res Function(NodeEvent_IncomingCancelled) _then;

/// Create a copy of NodeEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? session = null,Object? byPeer = null,}) {
  return _then(NodeEvent_IncomingCancelled(
session: null == session ? _self.session : session // ignore: cast_nullable_to_non_nullable
as String,byPeer: null == byPeer ? _self.byPeer : byPeer // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc
mixin _$SendUpdate {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SendUpdate()';
}


}

/// @nodoc
class $SendUpdateCopyWith<$Res>  {
$SendUpdateCopyWith(SendUpdate _, $Res Function(SendUpdate) __);
}


/// Adds pattern-matching-related methods to [SendUpdate].
extension SendUpdatePatterns on SendUpdate {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SendUpdate_Prepared value)?  prepared,TResult Function( SendUpdate_ConfirmCode value)?  confirmCode,TResult Function( SendUpdate_Connected value)?  connected,TResult Function( SendUpdate_Accepted value)?  accepted,TResult Function( SendUpdate_Progress value)?  progress,TResult Function( SendUpdate_Reconnecting value)?  reconnecting,TResult Function( SendUpdate_FileSent value)?  fileSent,TResult Function( SendUpdate_Done value)?  done,TResult Function( SendUpdate_Cancelled value)?  cancelled,TResult Function( SendUpdate_Failed value)?  failed,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SendUpdate_Prepared() when prepared != null:
return prepared(_that);case SendUpdate_ConfirmCode() when confirmCode != null:
return confirmCode(_that);case SendUpdate_Connected() when connected != null:
return connected(_that);case SendUpdate_Accepted() when accepted != null:
return accepted(_that);case SendUpdate_Progress() when progress != null:
return progress(_that);case SendUpdate_Reconnecting() when reconnecting != null:
return reconnecting(_that);case SendUpdate_FileSent() when fileSent != null:
return fileSent(_that);case SendUpdate_Done() when done != null:
return done(_that);case SendUpdate_Cancelled() when cancelled != null:
return cancelled(_that);case SendUpdate_Failed() when failed != null:
return failed(_that);case _:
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

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SendUpdate_Prepared value)  prepared,required TResult Function( SendUpdate_ConfirmCode value)  confirmCode,required TResult Function( SendUpdate_Connected value)  connected,required TResult Function( SendUpdate_Accepted value)  accepted,required TResult Function( SendUpdate_Progress value)  progress,required TResult Function( SendUpdate_Reconnecting value)  reconnecting,required TResult Function( SendUpdate_FileSent value)  fileSent,required TResult Function( SendUpdate_Done value)  done,required TResult Function( SendUpdate_Cancelled value)  cancelled,required TResult Function( SendUpdate_Failed value)  failed,}){
final _that = this;
switch (_that) {
case SendUpdate_Prepared():
return prepared(_that);case SendUpdate_ConfirmCode():
return confirmCode(_that);case SendUpdate_Connected():
return connected(_that);case SendUpdate_Accepted():
return accepted(_that);case SendUpdate_Progress():
return progress(_that);case SendUpdate_Reconnecting():
return reconnecting(_that);case SendUpdate_FileSent():
return fileSent(_that);case SendUpdate_Done():
return done(_that);case SendUpdate_Cancelled():
return cancelled(_that);case SendUpdate_Failed():
return failed(_that);}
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SendUpdate_Prepared value)?  prepared,TResult? Function( SendUpdate_ConfirmCode value)?  confirmCode,TResult? Function( SendUpdate_Connected value)?  connected,TResult? Function( SendUpdate_Accepted value)?  accepted,TResult? Function( SendUpdate_Progress value)?  progress,TResult? Function( SendUpdate_Reconnecting value)?  reconnecting,TResult? Function( SendUpdate_FileSent value)?  fileSent,TResult? Function( SendUpdate_Done value)?  done,TResult? Function( SendUpdate_Cancelled value)?  cancelled,TResult? Function( SendUpdate_Failed value)?  failed,}){
final _that = this;
switch (_that) {
case SendUpdate_Prepared() when prepared != null:
return prepared(_that);case SendUpdate_ConfirmCode() when confirmCode != null:
return confirmCode(_that);case SendUpdate_Connected() when connected != null:
return connected(_that);case SendUpdate_Accepted() when accepted != null:
return accepted(_that);case SendUpdate_Progress() when progress != null:
return progress(_that);case SendUpdate_Reconnecting() when reconnecting != null:
return reconnecting(_that);case SendUpdate_FileSent() when fileSent != null:
return fileSent(_that);case SendUpdate_Done() when done != null:
return done(_that);case SendUpdate_Cancelled() when cancelled != null:
return cancelled(_that);case SendUpdate_Failed() when failed != null:
return failed(_that);case _:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( List<TransferFile> files,  BigInt totalSize)?  prepared,TResult Function( String fingerprint,  String verificationCode)?  confirmCode,TResult Function( String fingerprint,  String verificationCode)?  connected,TResult Function()?  accepted,TResult Function( String fileId,  BigInt sent,  BigInt size)?  progress,TResult Function( String fileId,  int attempt)?  reconnecting,TResult Function( String fileId,  bool alreadyThere)?  fileSent,TResult Function()?  done,TResult Function()?  cancelled,TResult Function( SendFailure reason,  String message)?  failed,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SendUpdate_Prepared() when prepared != null:
return prepared(_that.files,_that.totalSize);case SendUpdate_ConfirmCode() when confirmCode != null:
return confirmCode(_that.fingerprint,_that.verificationCode);case SendUpdate_Connected() when connected != null:
return connected(_that.fingerprint,_that.verificationCode);case SendUpdate_Accepted() when accepted != null:
return accepted();case SendUpdate_Progress() when progress != null:
return progress(_that.fileId,_that.sent,_that.size);case SendUpdate_Reconnecting() when reconnecting != null:
return reconnecting(_that.fileId,_that.attempt);case SendUpdate_FileSent() when fileSent != null:
return fileSent(_that.fileId,_that.alreadyThere);case SendUpdate_Done() when done != null:
return done();case SendUpdate_Cancelled() when cancelled != null:
return cancelled();case SendUpdate_Failed() when failed != null:
return failed(_that.reason,_that.message);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( List<TransferFile> files,  BigInt totalSize)  prepared,required TResult Function( String fingerprint,  String verificationCode)  confirmCode,required TResult Function( String fingerprint,  String verificationCode)  connected,required TResult Function()  accepted,required TResult Function( String fileId,  BigInt sent,  BigInt size)  progress,required TResult Function( String fileId,  int attempt)  reconnecting,required TResult Function( String fileId,  bool alreadyThere)  fileSent,required TResult Function()  done,required TResult Function()  cancelled,required TResult Function( SendFailure reason,  String message)  failed,}) {final _that = this;
switch (_that) {
case SendUpdate_Prepared():
return prepared(_that.files,_that.totalSize);case SendUpdate_ConfirmCode():
return confirmCode(_that.fingerprint,_that.verificationCode);case SendUpdate_Connected():
return connected(_that.fingerprint,_that.verificationCode);case SendUpdate_Accepted():
return accepted();case SendUpdate_Progress():
return progress(_that.fileId,_that.sent,_that.size);case SendUpdate_Reconnecting():
return reconnecting(_that.fileId,_that.attempt);case SendUpdate_FileSent():
return fileSent(_that.fileId,_that.alreadyThere);case SendUpdate_Done():
return done();case SendUpdate_Cancelled():
return cancelled();case SendUpdate_Failed():
return failed(_that.reason,_that.message);}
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( List<TransferFile> files,  BigInt totalSize)?  prepared,TResult? Function( String fingerprint,  String verificationCode)?  confirmCode,TResult? Function( String fingerprint,  String verificationCode)?  connected,TResult? Function()?  accepted,TResult? Function( String fileId,  BigInt sent,  BigInt size)?  progress,TResult? Function( String fileId,  int attempt)?  reconnecting,TResult? Function( String fileId,  bool alreadyThere)?  fileSent,TResult? Function()?  done,TResult? Function()?  cancelled,TResult? Function( SendFailure reason,  String message)?  failed,}) {final _that = this;
switch (_that) {
case SendUpdate_Prepared() when prepared != null:
return prepared(_that.files,_that.totalSize);case SendUpdate_ConfirmCode() when confirmCode != null:
return confirmCode(_that.fingerprint,_that.verificationCode);case SendUpdate_Connected() when connected != null:
return connected(_that.fingerprint,_that.verificationCode);case SendUpdate_Accepted() when accepted != null:
return accepted();case SendUpdate_Progress() when progress != null:
return progress(_that.fileId,_that.sent,_that.size);case SendUpdate_Reconnecting() when reconnecting != null:
return reconnecting(_that.fileId,_that.attempt);case SendUpdate_FileSent() when fileSent != null:
return fileSent(_that.fileId,_that.alreadyThere);case SendUpdate_Done() when done != null:
return done();case SendUpdate_Cancelled() when cancelled != null:
return cancelled();case SendUpdate_Failed() when failed != null:
return failed(_that.reason,_that.message);case _:
  return null;

}
}

}

/// @nodoc


class SendUpdate_Prepared extends SendUpdate {
  const SendUpdate_Prepared({required  List<TransferFile> files, required this.totalSize}): _files = files,super._();
  

/// Files in offer order.
 final  List<TransferFile> _files;
/// Files in offer order.
 List<TransferFile> get files {
  if (_files is EqualUnmodifiableListView) return _files;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_files);
}

/// Sum of the file sizes.
 final  BigInt totalSize;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendUpdate_PreparedCopyWith<SendUpdate_Prepared> get copyWith => _$SendUpdate_PreparedCopyWithImpl<SendUpdate_Prepared>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Prepared&&const DeepCollectionEquality().equals(other.files, _files)&&(identical(other.totalSize, totalSize) || other.totalSize == totalSize));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_files),totalSize);
}

@override
String toString() {
    return 'SendUpdate.prepared(files: $files, totalSize: $totalSize)';
}


}

/// @nodoc
abstract mixin class $SendUpdate_PreparedCopyWith<$Res> implements $SendUpdateCopyWith<$Res> {
  factory $SendUpdate_PreparedCopyWith(SendUpdate_Prepared value, $Res Function(SendUpdate_Prepared) _then) = _$SendUpdate_PreparedCopyWithImpl;
@useResult
$Res call({
 List<TransferFile> files, BigInt totalSize
});




}
/// @nodoc
class _$SendUpdate_PreparedCopyWithImpl<$Res>
    implements $SendUpdate_PreparedCopyWith<$Res> {
  _$SendUpdate_PreparedCopyWithImpl(this._self, this._then);

  final SendUpdate_Prepared _self;
  final $Res Function(SendUpdate_Prepared) _then;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? files = null,Object? totalSize = null,}) {
  return _then(SendUpdate_Prepared(
files: null == files ? _self._files : files // ignore: cast_nullable_to_non_nullable
as List<TransferFile>,totalSize: null == totalSize ? _self.totalSize : totalSize // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class SendUpdate_ConfirmCode extends SendUpdate {
  const SendUpdate_ConfirmCode({required this.fingerprint, required this.verificationCode}): super._();
  

/// The receiver's proven fingerprint.
 final  String fingerprint;
/// The code both screens show.
 final  String verificationCode;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendUpdate_ConfirmCodeCopyWith<SendUpdate_ConfirmCode> get copyWith => _$SendUpdate_ConfirmCodeCopyWithImpl<SendUpdate_ConfirmCode>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_ConfirmCode&&(identical(other.fingerprint, fingerprint) || other.fingerprint == fingerprint)&&(identical(other.verificationCode, verificationCode) || other.verificationCode == verificationCode));
}


@override
int get hashCode {
    return Object.hash(runtimeType,fingerprint,verificationCode);
}

@override
String toString() {
    return 'SendUpdate.confirmCode(fingerprint: $fingerprint, verificationCode: $verificationCode)';
}


}

/// @nodoc
abstract mixin class $SendUpdate_ConfirmCodeCopyWith<$Res> implements $SendUpdateCopyWith<$Res> {
  factory $SendUpdate_ConfirmCodeCopyWith(SendUpdate_ConfirmCode value, $Res Function(SendUpdate_ConfirmCode) _then) = _$SendUpdate_ConfirmCodeCopyWithImpl;
@useResult
$Res call({
 String fingerprint, String verificationCode
});




}
/// @nodoc
class _$SendUpdate_ConfirmCodeCopyWithImpl<$Res>
    implements $SendUpdate_ConfirmCodeCopyWith<$Res> {
  _$SendUpdate_ConfirmCodeCopyWithImpl(this._self, this._then);

  final SendUpdate_ConfirmCode _self;
  final $Res Function(SendUpdate_ConfirmCode) _then;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? fingerprint = null,Object? verificationCode = null,}) {
  return _then(SendUpdate_ConfirmCode(
fingerprint: null == fingerprint ? _self.fingerprint : fingerprint // ignore: cast_nullable_to_non_nullable
as String,verificationCode: null == verificationCode ? _self.verificationCode : verificationCode // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SendUpdate_Connected extends SendUpdate {
  const SendUpdate_Connected({required this.fingerprint, required this.verificationCode}): super._();
  

/// The receiver's proven fingerprint.
 final  String fingerprint;
/// The code both screens show.
 final  String verificationCode;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendUpdate_ConnectedCopyWith<SendUpdate_Connected> get copyWith => _$SendUpdate_ConnectedCopyWithImpl<SendUpdate_Connected>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Connected&&(identical(other.fingerprint, fingerprint) || other.fingerprint == fingerprint)&&(identical(other.verificationCode, verificationCode) || other.verificationCode == verificationCode));
}


@override
int get hashCode {
    return Object.hash(runtimeType,fingerprint,verificationCode);
}

@override
String toString() {
    return 'SendUpdate.connected(fingerprint: $fingerprint, verificationCode: $verificationCode)';
}


}

/// @nodoc
abstract mixin class $SendUpdate_ConnectedCopyWith<$Res> implements $SendUpdateCopyWith<$Res> {
  factory $SendUpdate_ConnectedCopyWith(SendUpdate_Connected value, $Res Function(SendUpdate_Connected) _then) = _$SendUpdate_ConnectedCopyWithImpl;
@useResult
$Res call({
 String fingerprint, String verificationCode
});




}
/// @nodoc
class _$SendUpdate_ConnectedCopyWithImpl<$Res>
    implements $SendUpdate_ConnectedCopyWith<$Res> {
  _$SendUpdate_ConnectedCopyWithImpl(this._self, this._then);

  final SendUpdate_Connected _self;
  final $Res Function(SendUpdate_Connected) _then;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? fingerprint = null,Object? verificationCode = null,}) {
  return _then(SendUpdate_Connected(
fingerprint: null == fingerprint ? _self.fingerprint : fingerprint // ignore: cast_nullable_to_non_nullable
as String,verificationCode: null == verificationCode ? _self.verificationCode : verificationCode // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class SendUpdate_Accepted extends SendUpdate {
  const SendUpdate_Accepted(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Accepted);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SendUpdate.accepted()';
}


}




/// @nodoc


class SendUpdate_Progress extends SendUpdate {
  const SendUpdate_Progress({required this.fileId, required this.sent, required this.size}): super._();
  

/// File id.
 final  String fileId;
/// Bytes sent so far.
 final  BigInt sent;
/// File size.
 final  BigInt size;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendUpdate_ProgressCopyWith<SendUpdate_Progress> get copyWith => _$SendUpdate_ProgressCopyWithImpl<SendUpdate_Progress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Progress&&(identical(other.fileId, fileId) || other.fileId == fileId)&&(identical(other.sent, sent) || other.sent == sent)&&(identical(other.size, size) || other.size == size));
}


@override
int get hashCode {
    return Object.hash(runtimeType,fileId,sent,size);
}

@override
String toString() {
    return 'SendUpdate.progress(fileId: $fileId, sent: $sent, size: $size)';
}


}

/// @nodoc
abstract mixin class $SendUpdate_ProgressCopyWith<$Res> implements $SendUpdateCopyWith<$Res> {
  factory $SendUpdate_ProgressCopyWith(SendUpdate_Progress value, $Res Function(SendUpdate_Progress) _then) = _$SendUpdate_ProgressCopyWithImpl;
@useResult
$Res call({
 String fileId, BigInt sent, BigInt size
});




}
/// @nodoc
class _$SendUpdate_ProgressCopyWithImpl<$Res>
    implements $SendUpdate_ProgressCopyWith<$Res> {
  _$SendUpdate_ProgressCopyWithImpl(this._self, this._then);

  final SendUpdate_Progress _self;
  final $Res Function(SendUpdate_Progress) _then;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? fileId = null,Object? sent = null,Object? size = null,}) {
  return _then(SendUpdate_Progress(
fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,sent: null == sent ? _self.sent : sent // ignore: cast_nullable_to_non_nullable
as BigInt,size: null == size ? _self.size : size // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class SendUpdate_Reconnecting extends SendUpdate {
  const SendUpdate_Reconnecting({required this.fileId, required this.attempt}): super._();
  

/// File id.
 final  String fileId;
/// 1 for the first retry, then 2, 3, ...
 final  int attempt;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendUpdate_ReconnectingCopyWith<SendUpdate_Reconnecting> get copyWith => _$SendUpdate_ReconnectingCopyWithImpl<SendUpdate_Reconnecting>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Reconnecting&&(identical(other.fileId, fileId) || other.fileId == fileId)&&(identical(other.attempt, attempt) || other.attempt == attempt));
}


@override
int get hashCode {
    return Object.hash(runtimeType,fileId,attempt);
}

@override
String toString() {
    return 'SendUpdate.reconnecting(fileId: $fileId, attempt: $attempt)';
}


}

/// @nodoc
abstract mixin class $SendUpdate_ReconnectingCopyWith<$Res> implements $SendUpdateCopyWith<$Res> {
  factory $SendUpdate_ReconnectingCopyWith(SendUpdate_Reconnecting value, $Res Function(SendUpdate_Reconnecting) _then) = _$SendUpdate_ReconnectingCopyWithImpl;
@useResult
$Res call({
 String fileId, int attempt
});




}
/// @nodoc
class _$SendUpdate_ReconnectingCopyWithImpl<$Res>
    implements $SendUpdate_ReconnectingCopyWith<$Res> {
  _$SendUpdate_ReconnectingCopyWithImpl(this._self, this._then);

  final SendUpdate_Reconnecting _self;
  final $Res Function(SendUpdate_Reconnecting) _then;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? fileId = null,Object? attempt = null,}) {
  return _then(SendUpdate_Reconnecting(
fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,attempt: null == attempt ? _self.attempt : attempt // ignore: cast_nullable_to_non_nullable
as int,
  ));
}


}

/// @nodoc


class SendUpdate_FileSent extends SendUpdate {
  const SendUpdate_FileSent({required this.fileId, required this.alreadyThere}): super._();
  

/// File id.
 final  String fileId;
/// The receiver had the very same file already, so it was not sent.
 final  bool alreadyThere;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendUpdate_FileSentCopyWith<SendUpdate_FileSent> get copyWith => _$SendUpdate_FileSentCopyWithImpl<SendUpdate_FileSent>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_FileSent&&(identical(other.fileId, fileId) || other.fileId == fileId)&&(identical(other.alreadyThere, alreadyThere) || other.alreadyThere == alreadyThere));
}


@override
int get hashCode {
    return Object.hash(runtimeType,fileId,alreadyThere);
}

@override
String toString() {
    return 'SendUpdate.fileSent(fileId: $fileId, alreadyThere: $alreadyThere)';
}


}

/// @nodoc
abstract mixin class $SendUpdate_FileSentCopyWith<$Res> implements $SendUpdateCopyWith<$Res> {
  factory $SendUpdate_FileSentCopyWith(SendUpdate_FileSent value, $Res Function(SendUpdate_FileSent) _then) = _$SendUpdate_FileSentCopyWithImpl;
@useResult
$Res call({
 String fileId, bool alreadyThere
});




}
/// @nodoc
class _$SendUpdate_FileSentCopyWithImpl<$Res>
    implements $SendUpdate_FileSentCopyWith<$Res> {
  _$SendUpdate_FileSentCopyWithImpl(this._self, this._then);

  final SendUpdate_FileSent _self;
  final $Res Function(SendUpdate_FileSent) _then;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? fileId = null,Object? alreadyThere = null,}) {
  return _then(SendUpdate_FileSent(
fileId: null == fileId ? _self.fileId : fileId // ignore: cast_nullable_to_non_nullable
as String,alreadyThere: null == alreadyThere ? _self.alreadyThere : alreadyThere // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class SendUpdate_Done extends SendUpdate {
  const SendUpdate_Done(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Done);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SendUpdate.done()';
}


}




/// @nodoc


class SendUpdate_Cancelled extends SendUpdate {
  const SendUpdate_Cancelled(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Cancelled);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'SendUpdate.cancelled()';
}


}




/// @nodoc


class SendUpdate_Failed extends SendUpdate {
  const SendUpdate_Failed({required this.reason, required this.message}): super._();
  

/// What kind of failure.
 final  SendFailure reason;
/// Details, for logs.
 final  String message;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendUpdate_FailedCopyWith<SendUpdate_Failed> get copyWith => _$SendUpdate_FailedCopyWithImpl<SendUpdate_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is SendUpdate_Failed&&(identical(other.reason, reason) || other.reason == reason)&&(identical(other.message, message) || other.message == message));
}


@override
int get hashCode {
    return Object.hash(runtimeType,reason,message);
}

@override
String toString() {
    return 'SendUpdate.failed(reason: $reason, message: $message)';
}


}

/// @nodoc
abstract mixin class $SendUpdate_FailedCopyWith<$Res> implements $SendUpdateCopyWith<$Res> {
  factory $SendUpdate_FailedCopyWith(SendUpdate_Failed value, $Res Function(SendUpdate_Failed) _then) = _$SendUpdate_FailedCopyWithImpl;
@useResult
$Res call({
 SendFailure reason, String message
});




}
/// @nodoc
class _$SendUpdate_FailedCopyWithImpl<$Res>
    implements $SendUpdate_FailedCopyWith<$Res> {
  _$SendUpdate_FailedCopyWithImpl(this._self, this._then);

  final SendUpdate_Failed _self;
  final $Res Function(SendUpdate_Failed) _then;

/// Create a copy of SendUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? reason = null,Object? message = null,}) {
  return _then(SendUpdate_Failed(
reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as SendFailure,message: null == message ? _self.message : message // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

// dart format on
