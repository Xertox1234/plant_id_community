/// User profile model matching Django backend UserProfileSerializer
///
/// This model represents the complete user profile data from the backend.
/// Fields are based on `apps/users/serializers.py::UserProfileSerializer`
class UserProfile {
  /// Unique user ID
  final int id;

  /// Unique username (read-only on backend)
  final String username;

  /// User's email address
  final String email;

  /// First name (optional)
  final String? firstName;

  /// Last name (optional)
  final String? lastName;

  /// Display name (read-only, computed from first_name + last_name)
  final String? displayName;

  /// User biography/about section
  final String? bio;

  /// User's location (city, country)
  final String? location;

  /// User's website URL
  final String? website;

  /// Gardening experience level (beginner, intermediate, expert)
  final String? gardeningExperience;

  /// Profile avatar URL (full size)
  final String? avatar;

  /// Profile avatar thumbnail URL (for lists/cards)
  final String? avatarThumbnail;

  /// Enable email notifications
  final bool emailNotifications;

  /// Enable plant identification notifications
  final bool plantIdNotifications;

  /// Enable forum notifications
  final bool forumNotifications;

  /// Record which email links this person opens and which blog posts
  /// they read (todo 701). Off stops both
  final bool usageRecords;

  /// Push about the events this person is attending. No other switch holds it
  /// back
  final bool eventPushNotifications;

  /// Email about the events this person is attending. Held back while
  /// [emailNotifications] is off
  final bool eventEmailNotifications;

  /// Number of followers (read-only)
  final int followerCount;

  /// Number of users following (read-only)
  final int followingCount;

  /// Number of plants identified (read-only)
  final int plantsIdentified;

  /// Number of identifications helped with (read-only)
  final int identificationsHelped;

  /// Number of forum posts (read-only)
  final int forumPostsCount;

  /// Number of plant collections (read-only)
  final int plantCollectionsCount;

  /// Account creation date
  final DateTime dateJoined;

  /// Last login timestamp
  final DateTime? lastLogin;

  const UserProfile({
    required this.id,
    required this.username,
    required this.email,
    this.firstName,
    this.lastName,
    this.displayName,
    this.bio,
    this.location,
    this.website,
    this.gardeningExperience,
    this.avatar,
    this.avatarThumbnail,
    this.emailNotifications = true,
    this.plantIdNotifications = true,
    this.forumNotifications = true,
    this.usageRecords = true,
    this.eventPushNotifications = true,
    this.eventEmailNotifications = true,
    this.followerCount = 0,
    this.followingCount = 0,
    this.plantsIdentified = 0,
    this.identificationsHelped = 0,
    this.forumPostsCount = 0,
    this.plantCollectionsCount = 0,
    required this.dateJoined,
    this.lastLogin,
  });

  /// Copy with new values
  UserProfile copyWith({
    int? id,
    String? username,
    String? email,
    String? firstName,
    String? lastName,
    String? displayName,
    String? bio,
    String? location,
    String? website,
    String? gardeningExperience,
    String? avatar,
    String? avatarThumbnail,
    bool? emailNotifications,
    bool? plantIdNotifications,
    bool? forumNotifications,
    bool? usageRecords,
    bool? eventPushNotifications,
    bool? eventEmailNotifications,
    int? followerCount,
    int? followingCount,
    int? plantsIdentified,
    int? identificationsHelped,
    int? forumPostsCount,
    int? plantCollectionsCount,
    DateTime? dateJoined,
    DateTime? lastLogin,
  }) {
    return UserProfile(
      id: id ?? this.id,
      username: username ?? this.username,
      email: email ?? this.email,
      firstName: firstName ?? this.firstName,
      lastName: lastName ?? this.lastName,
      displayName: displayName ?? this.displayName,
      bio: bio ?? this.bio,
      location: location ?? this.location,
      website: website ?? this.website,
      gardeningExperience: gardeningExperience ?? this.gardeningExperience,
      avatar: avatar ?? this.avatar,
      avatarThumbnail: avatarThumbnail ?? this.avatarThumbnail,
      emailNotifications: emailNotifications ?? this.emailNotifications,
      plantIdNotifications: plantIdNotifications ?? this.plantIdNotifications,
      forumNotifications: forumNotifications ?? this.forumNotifications,
      usageRecords: usageRecords ?? this.usageRecords,
      eventPushNotifications:
          eventPushNotifications ?? this.eventPushNotifications,
      eventEmailNotifications:
          eventEmailNotifications ?? this.eventEmailNotifications,
      followerCount: followerCount ?? this.followerCount,
      followingCount: followingCount ?? this.followingCount,
      plantsIdentified: plantsIdentified ?? this.plantsIdentified,
      identificationsHelped:
          identificationsHelped ?? this.identificationsHelped,
      forumPostsCount: forumPostsCount ?? this.forumPostsCount,
      plantCollectionsCount:
          plantCollectionsCount ?? this.plantCollectionsCount,
      dateJoined: dateJoined ?? this.dateJoined,
      lastLogin: lastLogin ?? this.lastLogin,
    );
  }

  /// Create UserProfile from JSON (backend response)
  ///
  /// Handles snake_case to camelCase conversion from Django backend
  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'] as int,
      username: json['username'] as String,
      email: json['email'] as String,
      firstName: json['first_name'] as String?,
      lastName: json['last_name'] as String?,
      displayName: json['display_name'] as String?,
      bio: json['bio'] as String?,
      location: json['location'] as String?,
      website: json['website'] as String?,
      gardeningExperience: json['gardening_experience'] as String?,
      avatar: json['avatar'] as String?,
      avatarThumbnail: json['avatar_thumbnail'] as String?,
      emailNotifications: json['email_notifications'] as bool? ?? true,
      plantIdNotifications: json['plant_id_notifications'] as bool? ?? true,
      forumNotifications: json['forum_notifications'] as bool? ?? true,
      usageRecords: json['usage_records'] as bool? ?? true,
      eventPushNotifications: json['event_push_notifications'] as bool? ?? true,
      eventEmailNotifications:
          json['event_email_notifications'] as bool? ?? true,
      followerCount: json['follower_count'] as int? ?? 0,
      followingCount: json['following_count'] as int? ?? 0,
      plantsIdentified: json['plants_identified'] as int? ?? 0,
      identificationsHelped: json['identifications_helped'] as int? ?? 0,
      forumPostsCount: json['forum_posts_count'] as int? ?? 0,
      plantCollectionsCount: json['plant_collections_count'] as int? ?? 0,
      dateJoined: DateTime.parse(json['date_joined'] as String),
      lastLogin: json['last_login'] != null
          ? DateTime.parse(json['last_login'] as String)
          : null,
    );
  }

  /// Convert to JSON for API requests (snake_case)
  ///
  /// Only includes editable fields
  Map<String, dynamic> toJson() {
    return {
      'first_name': firstName,
      'last_name': lastName,
      'bio': bio,
      'location': location,
      'website': website,
      'gardening_experience': gardeningExperience,
      'avatar': avatar,
      'email_notifications': emailNotifications,
      'plant_id_notifications': plantIdNotifications,
      'forum_notifications': forumNotifications,
      'usage_records': usageRecords,
      'event_push_notifications': eventPushNotifications,
      'event_email_notifications': eventEmailNotifications,
    };
  }

  /// Empty profile for initial state
  static UserProfile empty() {
    return UserProfile(
      id: 0,
      username: '',
      email: '',
      dateJoined: DateTime.now(),
    );
  }

  /// Get user's full display name or fallback to username
  String get fullName {
    if (displayName != null && displayName!.isNotEmpty) {
      return displayName!;
    }
    if (firstName != null || lastName != null) {
      return '${firstName ?? ''} ${lastName ?? ''}'.trim();
    }
    return username;
  }

  /// Check if profile is complete (has bio and location)
  bool get isProfileComplete {
    return bio != null &&
        bio!.isNotEmpty &&
        location != null &&
        location!.isNotEmpty;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is UserProfile &&
        other.id == id &&
        other.username == username &&
        other.email == email &&
        other.firstName == firstName &&
        other.lastName == lastName &&
        other.displayName == displayName &&
        other.bio == bio &&
        other.location == location &&
        other.website == website &&
        other.gardeningExperience == gardeningExperience &&
        other.avatar == avatar &&
        other.avatarThumbnail == avatarThumbnail &&
        other.emailNotifications == emailNotifications &&
        other.plantIdNotifications == plantIdNotifications &&
        other.forumNotifications == forumNotifications &&
        other.usageRecords == usageRecords &&
        other.eventPushNotifications == eventPushNotifications &&
        other.eventEmailNotifications == eventEmailNotifications &&
        other.followerCount == followerCount &&
        other.followingCount == followingCount &&
        other.plantsIdentified == plantsIdentified &&
        other.identificationsHelped == identificationsHelped &&
        other.forumPostsCount == forumPostsCount &&
        other.plantCollectionsCount == plantCollectionsCount &&
        other.dateJoined == dateJoined &&
        other.lastLogin == lastLogin;
  }

  @override
  int get hashCode => Object.hashAll([
    id,
    username,
    email,
    firstName,
    lastName,
    displayName,
    bio,
    location,
    website,
    gardeningExperience,
    avatar,
    avatarThumbnail,
    emailNotifications,
    plantIdNotifications,
    forumNotifications,
    usageRecords,
    eventPushNotifications,
    eventEmailNotifications,
    followerCount,
    followingCount,
    plantsIdentified,
    identificationsHelped,
    forumPostsCount,
    plantCollectionsCount,
    dateJoined,
    lastLogin,
  ]);
}
