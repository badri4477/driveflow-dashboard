import 'dart:convert';
import 'package:carzzi/widgets/top_snackbar.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../state/navigation_provider.dart';

import '../core/app_colors.dart';
import '../core/app_spacing.dart';
import '../core/app_styles.dart';
import '../core/form_validation.dart';
import '../core/api_client.dart';
import '../core/storage.dart';
import '../models/booking.dart';
import '../models/service.dart';
import '../models/vehicle.dart';
import '../services/booking_service.dart';
import '../services/catalog_service.dart';
import '../core/socket_sync.dart';
import '../widgets/global_sync_refresh.dart';
import '../services/vehicle_service.dart';
import '../services/review_service.dart';
import '../state/auth_provider.dart';
import '../services/coupon_service.dart';
import '../utils/coupon_utils.dart';
import '../utils/string_utils.dart';
import '../widgets/customer_drawer.dart';
import '../widgets/coupon_slider.dart';
import '../utils/auth_gate.dart';

class CustomerDashboardPage extends StatefulWidget {
  const CustomerDashboardPage({super.key});

  @override
  State<CustomerDashboardPage> createState() => _CustomerDashboardPageState();
}

class _CustomerDashboardPageState extends State<CustomerDashboardPage> {
  final _catalogService = CatalogService();
  final _vehicleService = VehicleService();
  final _bookingService = BookingService();
  final _reviewService = ReviewService();
  final _couponService = CouponService();
  final _scrollController = ScrollController();
  String? _selectedVehicleId;

  bool _loading = false;
  String? _error;
  DateTime? _lastLoadedAt;
  bool _isShowingNoVehicleDialog = false;

  List<ServiceItem> _services = [];
  List<Vehicle> _vehicles = [];
  List<Booking> _bookings = [];
  List<dynamic> _coupons = [];
  List<Map<String, dynamic>> _reviews = [];
  Booking? _upcomingBookingCached;

  @override
  void initState() {
    super.initState();

    // Load data after first frame
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _restoreAndLoad();
      }
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _restoreAndLoad() async {
    await _loadFromCache();
    await _load(isInitial: true);
  }

  Future<void> _loadFromCache() async {
    if (!mounted) return;
    try {
      final currentUserId = await AppStorage().getUserId();
      if (currentUserId == null || currentUserId.isEmpty) return;

      final jsonStr = await AppStorage().getDashboardJson();
      if (jsonStr == null || jsonStr.isEmpty) return;
      final decoded = jsonDecode(jsonStr);
      if (decoded is! Map) return;
      final map = Map<String, dynamic>.from(decoded);

      final cachedUserId = map['userId']?.toString();
      if (cachedUserId == null ||
          cachedUserId.isEmpty ||
          cachedUserId != currentUserId) {
        await AppStorage().clearDashboard();
        return;
      }

      final coupons = (map['coupons'] as List? ?? [])
          .where((c) => c is Map && c['isActive'] == true)
          .toList();

      final vehicles = <Vehicle>[];
      final v = map['vehicles'];
      if (v is List) {
        for (final e in v) {
          if (e is Map<String, dynamic>) {
            vehicles.add(Vehicle.fromJson(e));
          } else if (e is Map) {
            vehicles.add(Vehicle.fromJson(Map<String, dynamic>.from(e)));
          }
        }
      }

      final bookings = <Booking>[];
      final b = map['bookings'];
      if (b is List) {
        for (final e in b) {
          if (e is Map<String, dynamic>) {
            bookings.add(Booking.fromJson(e));
          } else if (e is Map) {
            bookings.add(Booking.fromJson(Map<String, dynamic>.from(e)));
          }
        }
      }

      final services = <ServiceItem>[];
      final s = map['services'];
      if (s is List) {
        for (final e in s) {
          if (e is Map<String, dynamic>) {
            services.add(ServiceItem.fromJson(e));
          } else if (e is Map) {
            services.add(ServiceItem.fromJson(Map<String, dynamic>.from(e)));
          }
        }
      }

      final reviews = <Map<String, dynamic>>[];
      final r = map['reviews'];
      if (r is List) {
        for (final e in r) {
          if (e is Map<String, dynamic>) {
            reviews.add(e);
          } else if (e is Map) {
            reviews.add(Map<String, dynamic>.from(e));
          }
        }
      }

      if (!mounted) return;
      final upcoming = _computeUpcomingBooking(bookings);

      setState(() {
        _vehicles = vehicles;
        _bookings = bookings;
        _services = services;
        _reviews = reviews;
        _coupons = coupons;
        _upcomingBookingCached = upcoming;
        if (_selectedVehicleId == null && _vehicles.isNotEmpty) {
          _selectedVehicleId = _vehicles.first.id;
        }
      });
    } catch (_) {}
  }

  Future<void> _persistDashboardState() async {
    try {
      final userId = await AppStorage().getUserId();
      final map = {
        'userId': userId,
        'vehicles': _vehicles.map((v) => v.toJson()).toList(),
        'bookings': _bookings.map((b) => b.toJson()).toList(),
        'services': _services.map((s) => s.toJson()).toList(),
        'reviews': _reviews,
        'coupons': _coupons,
        'updatedAt': DateTime.now().toIso8601String(),
      };
      await AppStorage().setDashboardJson(jsonEncode(map));
    } catch (_) {}
  }

  Future<void> _load({bool isInitial = false}) async {
    if (!mounted) return;

    final now = DateTime.now();
    if (!isInitial &&
        _lastLoadedAt != null &&
        now.difference(_lastLoadedAt!) < const Duration(seconds: 5)) {
      return;
    }
    _lastLoadedAt = now;

    // Only show full loading if it's the initial call or we have no data
    final shouldShowFullLoading =
        isInitial &&
        (_vehicles.isEmpty && _bookings.isEmpty && _services.isEmpty);

    if (shouldShowFullLoading) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final results = await Future.wait<dynamic>([
        _vehicleService
            .listMyVehicles(forceRefresh: isInitial)
            .catchError((e) => <Vehicle>[]),
        _bookingService.listMyBookings().catchError((e) => <Booking>[]),
        _catalogService
            .listServices(isQuickService: true)
            .catchError((e) => <ServiceItem>[]),
        _reviewService.getMyReviews().catchError(
          (e) => <Map<String, dynamic>>[],
        ),
        _couponService.getCoupons().catchError((e) => []),
      ]);

      if (mounted) {
        final vehicles = (results[0] as List<Vehicle>);
        final bookings = (results[1] as List<Booking>);
        final services = (results[2] as List<ServiceItem>);
        final reviews = (results[3] as List<Map<String, dynamic>>);
        final coupons = (results[4] as List<dynamic>);
        final user = context.read<AuthProvider>().user;

        // If everything is empty and it wasn't a background refresh, we might want to show an error
        // But usually we just show empty states.

        final upcoming = _computeUpcomingBooking(bookings);

        setState(() {
          _vehicles = vehicles;
          _bookings = bookings;
          _services = services;
          _reviews = reviews;
          _coupons = filterCouponsForUser(coupons: coupons, user: user);
          _upcomingBookingCached = upcoming;
          if (_selectedVehicleId == null && _vehicles.isNotEmpty) {
            _selectedVehicleId = _vehicles.first.id;
          }
          _loading = false;
        });

        // Show add vehicle popup if no vehicles found and not seen yet
        if (vehicles.isEmpty && !_isShowingNoVehicleDialog) {
          final hasSeen = await AppStorage().getHasSeenNoVehicleModal();
          if (!hasSeen && mounted) {
            setState(() => _isShowingNoVehicleDialog = true);
            Future.delayed(const Duration(milliseconds: 500), () {
              if (mounted) _showNoVehicleDialog();
            });
          }
        }

        await _persistDashboardState();
      }
    } catch (e) {
      if (e is ApiException && e.statusCode == 401) {
        if (!mounted) return;
        await handleUnauthorized(context);
        return;
      }
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  void _showNoVehicleDialog() {
    if (!mounted) return;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: isDark ? AppColors.backgroundSecondary : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        titlePadding: const EdgeInsets.fromLTRB(24, 12, 12, 0),
        title: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Add Your First Vehicle',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : Colors.black87,
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                AppStorage().setHasSeenNoVehicleModal(true);
                if (mounted) {
                  setState(() => _isShowingNoVehicleDialog = false);
                  Navigator.of(context).pop();
                }
              },
              child: Text(
                'Skip',
                style: TextStyle(color: isDark ? Colors.white60 : Colors.grey),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Please add a vehicle to start booking services and track maintenance.',
              textAlign: TextAlign.center,
              style: TextStyle(color: isDark ? Colors.white70 : Colors.black54),
            ),
            const SizedBox(height: 24),
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: AppColors.primaryBlue.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.directions_car,
                size: 40,
                color: AppColors.primaryBlue,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'No vehicles found',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
          ],
        ),
        actions: [
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: () {
                AppStorage().setHasSeenNoVehicleModal(true);
                if (mounted) {
                  setState(() => _isShowingNoVehicleDialog = false);
                  Navigator.of(context).pop();
                  Navigator.of(context).pushNamed('/add-vehicle');
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primaryBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 4,
              ),
              icon: const Icon(Icons.add),
              label: const Text(
                'Add Vehicle',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Removed unused _openAddVehicleSheet (functionality available in MyVehicles page)

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good Morning';
    if (hour < 17) return 'Good Afternoon';
    return 'Good Evening';
  }

  DateTime? _parseDate(String value) {
    try {
      return DateTime.parse(value).toLocal();
    } catch (_) {
      return null;
    }
  }

  String _formatDate(BuildContext context, String value) {
    final dt = _parseDate(value);
    if (dt == null) return value;
    return '${dt.month}/${dt.day}/${dt.year}';
  }

  String _formatTime(BuildContext context, String value) {
    final dt = _parseDate(value);
    if (dt == null) return '';
    return TimeOfDay.fromDateTime(dt).format(context);
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'CREATED':
        return 'Booked';
      case 'ASSIGNED':
        return 'Assigned';
      case 'ACCEPTED':
        return 'Accepted';
      case 'REACHED_CUSTOMER':
        return 'Driver Reached';
      case 'VEHICLE_PICKED':
        return 'Vehicle Picked';
      case 'REACHED_MERCHANT':
        return 'Reached Garage';
      case 'VEHICLE_AT_MERCHANT':
        return 'At Garage';
      case 'SERVICE_STARTED':
      case 'SERVICE_IN_PROGRESS':
        return 'Servicing';
      case 'SERVICE_COMPLETED':
        return 'Service is completed.';
      case 'OUT_FOR_DELIVERY':
        return 'Out for Delivery';
      case 'DELIVERED':
        return 'Completed';
      case 'COMPLETED':
        return 'Completed';
      case 'CANCELLED':
        return 'Cancelled';
      default:
        return status;
    }
  }

  Booking? _upcomingBooking() {
    if (_upcomingBookingCached != null) return _upcomingBookingCached;
    final computed = _computeUpcomingBooking(_bookings);
    _upcomingBookingCached = computed;
    return computed;
  }

  Booking? _computeUpcomingBooking(List<Booking> source) {
    final active = source
        .where(
          (b) =>
              b.status != 'DELIVERED' &&
              b.status != 'COMPLETED' &&
              b.status != 'CANCELLED',
        )
        .toList();
    if (active.isEmpty) return null;

    final inProgressStatuses = [
      'ASSIGNED',
      'ACCEPTED',
      'STAFF_REACHED_MERCHANT',
      'PICKUP_BATTERY_TIRE',
      'MERCHANT_INSPECTION',
      'PENDING_APPROVAL',
      'SERVICE_STARTED',
      'CAR_WASH_STARTED',
      'INSTALLATION',
      'OUT_FOR_DELIVERY',
      'VEHICLE_PICKED',
      'REACHED_MERCHANT',
      'REACHED_CUSTOMER',
    ];

    active.sort((a, b) {
      final aInProgress = inProgressStatuses.contains(a.status);
      final bInProgress = inProgressStatuses.contains(b.status);

      if (aInProgress && !bInProgress) return -1;
      if (!aInProgress && bInProgress) return 1;

      final da = _parseDate(a.date) ?? DateTime(1900);
      final db = _parseDate(b.date) ?? DateTime(1900);
      return db.compareTo(da); // DESCENDING - Most recent first
    });

    return active.first;
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return GlobalSyncRefresh(
      entities: SyncEntities.customerHub,
      onSync: () {
        if (!_loading && mounted) _load();
      },
      child: Scaffold(
      extendBody: true,
      backgroundColor: isDark
          ? AppColors.backgroundPrimary
          : AppColors.backgroundPrimaryLight,
      drawer: const CustomerDrawer(currentRouteName: '/customer'),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 8,
        automaticallyImplyLeading: false,
        leading: Builder(
          builder: (context) => Container(
            margin: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.28)
                    : Colors.black.withValues(alpha: 0.16),
                width: 1.0,
              ),
            ),
            child: IconButton(
              icon: Icon(
                Icons.menu,
                color: isDark ? Colors.white : Colors.black87,
              ),
              tooltip: 'Menu',
              onPressed: () => Scaffold.of(context).openDrawer(),
            ),
          ),
        ),
        title: null,
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: ListView(
              controller: _scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(16, 14, 16, 110 + bottomInset),
              children: [
                Selector<AuthProvider, String>(
                  selector: (_, auth) {
                    final rawName = (auth.user?.name ?? '').trim();
                    return rawName.isEmpty ? '' : rawName.split(' ').first;
                  },
                  builder: (context, firstName, _) {
                    return _GreetingHeader(
                      greeting: _greeting(),
                      name: firstName,
                      tagline: 'Track your service status',
                    );
                  },
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Special Offers',
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: isDark ? Colors.white70 : Colors.black54,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pushNamed(context, '/coupons'),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('View All'),
                    ),
                  ],
                ),
                CouponSlider(initialCoupons: _coupons),
                AppSpacing.verticalSmall,
                if (_loading && _vehicles.isEmpty && _bookings.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 32),
                    child: Center(child: CircularProgressIndicator.adaptive()),
                  )
                else if (_error != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: AppSpacing.section,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.error_outline,
                            size: 48,
                            color: isDark ? Colors.red[300] : Colors.red[600],
                          ),
                          AppSpacing.verticalSmall,
                          Text(
                            'Failed to load dashboard',
                            style: Theme.of(context).textTheme.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                          AppSpacing.verticalSmall,
                          Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: isDark
                                      ? Colors.white70
                                      : Colors.black54,
                                ),
                          ),
                          AppSpacing.verticalMedium,
                          OutlinedButton(
                            onPressed: _load,
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  )
                else ...[
                  RepaintBoundary(
                    child: _UpcomingBookingCard(
                      booking: _upcomingBooking(),
                      vehicles: _vehicles,
                      selectedVehicleId: _selectedVehicleId,
                      onSelectVehicle: (id) => setState(() {
                        _selectedVehicleId = id;
                      }),
                      statusLabel: _statusLabel,
                      formatDate: (v) => _formatDate(context, v),
                      formatTime: (v) => _formatTime(context, v),
                    ),
                  ),
                  AppSpacing.verticalDefault,
                  if (_vehicles.isEmpty) const _AddVehicleCta(),
                  AppSpacing.verticalDefault,
                  _QuickServicesSection(services: _services),
                  AppSpacing.verticalDefault,
                  _MyVehiclesSection(vehicles: _vehicles),
                  AppSpacing.verticalDefault,
                  _RecentBookingsSection(
                    bookings: _bookings,
                    reviews: _reviews,
                    statusLabel: _statusLabel,
                    formatDate: (v) => _formatDate(context, v),
                    formatTime: (v) => _formatTime(context, v),
                    onRefresh: _load,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
    );
  }
}

class _AddVehicleCta extends StatelessWidget {
  const _AddVehicleCta();

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: AppSpacing.edgeInsetsAllDefault,
      decoration: BoxDecoration(
        color: isDark ? AppColors.backgroundSecondary : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark ? AppColors.borderColor : AppColors.borderColorLight,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.05),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: isDark
                  ? AppColors.backgroundSurface
                  : AppColors.backgroundSurfaceLight,
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.directions_car_filled_outlined,
              color: AppColors.primaryBlue,
            ),
          ),
          AppSpacing.horizontalMedium,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Add your vehicle',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: isDark
                        ? AppColors.textPrimary
                        : AppColors.textPrimaryLight,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Save a vehicle to get quick bookings and updates.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: isDark
                        ? AppColors.textSecondary
                        : AppColors.textSecondaryLight,
                  ),
                ),
              ],
            ),
          ),
          AppSpacing.horizontalMedium,
          Container(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [AppColors.primaryBlue, AppColors.primaryBlueDark],
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: ElevatedButton(
              onPressed: () {
                context.read<NavigationProvider>().setTab(0);
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.transparent,
                shadowColor: Colors.transparent,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('Add Vehicle'),
            ),
          ),
        ],
      ),
    );
  }
}

class _UpcomingBookingCard extends StatelessWidget {
  final Booking? booking;
  final List<Vehicle> vehicles;
  final String? selectedVehicleId;
  final ValueChanged<String> onSelectVehicle;
  final String Function(String status) statusLabel;
  final String Function(String value) formatDate;
  final String Function(String value) formatTime;

  const _UpcomingBookingCard({
    required this.booking,
    required this.vehicles,
    required this.selectedVehicleId,
    required this.onSelectVehicle,
    required this.statusLabel,
    required this.formatDate,
    required this.formatTime,
  });

  double _statusProgress(String status) {
    switch (status) {
      case 'CREATED':
        return 0.06;
      case 'ASSIGNED':
        return 0.14;
      case 'ACCEPTED':
        return 0.22;
      case 'REACHED_CUSTOMER':
        return 0.32;
      case 'VEHICLE_PICKED':
        return 0.42;
      case 'REACHED_MERCHANT':
        return 0.52;
      case 'VEHICLE_AT_MERCHANT':
        return 0.62;
      case 'JOB_CARD':
        return 0.72;
      case 'SERVICE_STARTED':
        return 0.84;
      case 'SERVICE_COMPLETED':
        return 0.93;
      case 'OUT_FOR_DELIVERY':
        return 0.96;
      case 'DELIVERED':
        return 1.0;
      case 'COMPLETED':
        return 1.0;
      case 'CANCELLED':
        return 0.0;
      default:
        return 0.2;
    }
  }

  @override
  Widget build(BuildContext context) {
    final booking = this.booking;
    if (booking == null) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryService = booking.services.isNotEmpty
        ? booking.services.first.name
        : 'Service';

    final progress = _statusProgress(booking.status).clamp(0.0, 1.0);
    final percent = (progress * 100).round();
    final miniCount = vehicles.length > 6 ? 6 : vehicles.length;

    Widget miniVehicle(Vehicle v) {
      final selected = selectedVehicleId == v.id;
      return InkWell(
        onTap: () => onSelectVehicle(v.id),
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: 98,
          padding: AppSpacing.edgeInsetsAllSmall,
          decoration: BoxDecoration(
            color: selected
                ? (isDark
                      ? AppColors.backgroundSurface
                      : AppColors.backgroundSurfaceLight)
                : (isDark ? AppColors.backgroundSecondary : Colors.white),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected
                  ? AppColors.primaryBlue
                  : (isDark
                        ? AppColors.borderColor
                        : AppColors.borderColorLight),
              width: selected ? 2 : 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.05),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.backgroundSurface
                      : AppColors.backgroundSurfaceLight,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(
                  Icons.directions_car_filled_outlined,
                  color: AppColors.primaryBlue,
                  size: 20,
                ),
              ),
              AppSpacing.verticalSmall,
              Text(
                v.make,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: isDark
                      ? AppColors.textPrimary
                      : AppColors.textPrimaryLight,
                ),
              ),
              Text(
                v.licensePlate.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  color: isDark
                      ? AppColors.textSecondary
                      : AppColors.textSecondaryLight,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return InkWell(
      onTap: () =>
          Navigator.pushNamed(context, '/track', arguments: booking.id),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: AppSpacing.edgeInsetsAllDefault,
        decoration: BoxDecoration(
          color: isDark ? AppColors.backgroundSecondary : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark ? AppColors.borderColor : AppColors.borderColorLight,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.05),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Service in progress',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: isDark
                              ? AppColors.textSecondary
                              : AppColors.textSecondaryLight,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        primaryService,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: isDark
                              ? AppColors.textPrimary
                              : AppColors.textPrimaryLight,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 56,
                  height: 56,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 6,
                        backgroundColor: isDark
                            ? AppColors.borderColor
                            : AppColors.borderColorLight,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          AppColors.primaryBlue,
                        ),
                      ),
                      Text(
                        '$percent%',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: isDark
                              ? AppColors.textPrimary
                              : AppColors.textPrimaryLight,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            AppSpacing.verticalMedium,
            Container(
              height: 98,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: isDark
                    ? AppColors.backgroundSurface
                    : AppColors.backgroundSurfaceLight,
                border: Border.all(
                  color: isDark
                      ? AppColors.borderColor
                      : AppColors.borderColorLight,
                ),
              ),
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: FractionallySizedBox(
                      widthFactor: 0.44,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.only(
                          topRight: Radius.circular(16),
                          bottomRight: Radius.circular(16),
                        ),
                        child: Container(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                AppColors.primaryBlueSoft,
                                AppColors.primaryBlue,
                              ],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 16,
                    top: 18,
                    child: Transform.rotate(
                      angle: -0.08,
                      child: Icon(
                        Icons.two_wheeler,
                        size: 64,
                        color: AppColors.primaryBlue.withValues(
                          alpha: isDark ? 0.65 : 0.15,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    right: 12,
                    top: 18,
                    child: Transform.rotate(
                      angle: 0.08,
                      child: Icon(
                        Icons.directions_car_filled,
                        size: 68,
                        color: AppColors.primaryBlueDark.withValues(
                          alpha: isDark ? 0.55 : 0.25,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 14,
                    bottom: 12,
                    right: 14,
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? AppColors.backgroundPrimary
                                : Colors.white,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: isDark
                                  ? AppColors.borderColor
                                  : AppColors.borderColorLight,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.analytics_outlined,
                                size: 16,
                                color: isDark
                                    ? AppColors.textPrimary
                                    : AppColors.textPrimaryLight,
                              ),
                              AppSpacing.horizontalSmall,
                              Text(
                                'Status: ${statusLabel(booking.status)}',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: isDark
                                          ? AppColors.textPrimary
                                          : AppColors.textPrimaryLight,
                                    ),
                              ),
                            ],
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${formatDate(booking.date)} • ${formatTime(booking.date)}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: isDark
                                    ? AppColors.textSecondary
                                    : AppColors.textSecondaryLight,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (booking.shouldShowCustomerDeliveryOtp) ...[
              AppSpacing.verticalMedium,
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.backgroundSurface
                      : AppColors.primaryBlue.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark
                        ? AppColors.borderColor
                        : AppColors.primaryBlue.withValues(alpha: 0.2),
                  ),
                ),
                child: Column(
                  children: [
                    Text(
                      (booking.carWash?.isCarWashService ?? false)
                          ? 'COMPLETION OTP'
                          : 'DELIVERY OTP',
                      style: TextStyle(
                        color: isDark
                            ? AppColors.textSecondary
                            : AppColors.primaryBlue,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      booking.deliveryOtp!.code,
                      style: TextStyle(
                        color: isDark
                            ? AppColors.textPrimary
                            : AppColors.primaryBlue,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 4,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
            ],
            AppSpacing.verticalMedium,
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Progress',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: isDark
                            ? AppColors.textPrimary
                            : AppColors.textPrimaryLight,
                      ),
                    ),
                    AppSpacing.horizontalSmall,
                    Text(
                      '$percent%',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: isDark
                            ? AppColors.textPrimary
                            : AppColors.textPrimaryLight,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                AppSpacing.verticalSmall,
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 8,
                    backgroundColor: isDark
                        ? AppColors.borderColor
                        : AppColors.borderColorLight,
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AppColors.primaryBlue,
                    ),
                  ),
                ),
              ],
            ),
            if (vehicles.isNotEmpty) ...[
              const SizedBox(height: 14),
              SizedBox(
                height: 108,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: miniCount,
                  separatorBuilder: (context, _) => AppSpacing.horizontalSmall,
                  itemBuilder: (context, index) => miniVehicle(vehicles[index]),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _QuickServicesSection extends StatelessWidget {
  final List<ServiceItem> services;

  const _QuickServicesSection({required this.services});

  @override
  Widget build(BuildContext context) {
    final items = services.take(4).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Quick Services',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            TextButton(
              onPressed: () => context.read<NavigationProvider>().setTab(0),
              child: const Text('View all'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 118,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: items.length,
            separatorBuilder: (context, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final s = items[index];
              return _QuickServiceTile(
                title: s.name,
                onTap: () {
                  final nav = context.read<NavigationProvider>();
                  final cat = (s.category ?? '').trim();
                  String route = '/services';

                  if (['Car Wash', 'Wash', 'Detailing'].contains(cat)) {
                    route = '/car-wash';
                  } else if (['Insurance', 'Essentials'].contains(cat)) {
                    route = '/essentials';
                  } else if ([
                    'Tyre & Battery',
                    'Tyres',
                    'Battery',
                    'Batteries',
                    'Tyre Service',
                    'Battery Service',
                    'Tires',
                  ].contains(cat)) {
                    route = '/tires';
                  }

                  nav.navigateTo(route, arguments: s);
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _MyVehiclesSection extends StatelessWidget {
  final List<Vehicle> vehicles;

  const _MyVehiclesSection({required this.vehicles});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'My Vehicles',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).pushNamed('/vehicles');
              },
              child: const Text('View all'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (vehicles.isEmpty)
          Text(
            'No vehicles yet. Add one to book services faster.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: isDark
                  ? AppColors.textSecondary
                  : AppColors.textSecondaryLight,
            ),
          )
        else
          SizedBox(
            height: 148,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              itemCount: vehicles.length,
              separatorBuilder: (context, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final v = vehicles[index];
                final cardWidth = MediaQuery.sizeOf(context).width * 0.7;
                return SizedBox(
                  width: cardWidth,
                  child: _MyVehicleCarouselCard(
                    vehicle: v,
                    onTap: () {
                      Navigator.of(
                        context,
                      ).pushNamed('/vehicle-detail', arguments: v);
                    },
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _MyVehicleCarouselCard extends StatelessWidget {
  final Vehicle vehicle;
  final VoidCallback onTap;

  const _MyVehicleCarouselCard({required this.vehicle, required this.onTap});

  Color _accentForType(String? type) {
    final t = type?.toLowerCase() ?? '';
    if (t.contains('bike')) return const Color(0xFF22D3EE);
    return AppColors.primaryBlue;
  }

  String _typeLabel(String? type) {
    if (type == null || type.trim().isEmpty) return 'VEHICLE';
    final t = type.toLowerCase();
    if (t.contains('car')) return 'CAR';
    if (t.contains('bike')) return 'BIKE';
    return type.toUpperCase();
  }

  IconData _iconForType(String? type) {
    final t = type?.toLowerCase() ?? '';
    if (t.contains('bike')) return Icons.two_wheeler_outlined;
    return Icons.directions_car_filled_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = _accentForType(vehicle.type);
    final title =
        '${vehicle.make} ${vehicle.model}${vehicle.variant != null && vehicle.variant!.trim().isNotEmpty ? ' ${vehicle.variant}' : ''}';

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          decoration: BoxDecoration(
            color: isDark ? AppColors.backgroundSecondary : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDark
                  ? AppColors.borderColor
                  : AppColors.borderColorLight,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.06),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: isDark
                            ? AppColors.backgroundSurface
                            : AppColors.backgroundSurfaceLight,
                        border: Border.all(
                          color: isDark
                              ? AppColors.borderColor
                              : AppColors.borderColorLight,
                        ),
                      ),
                      child: Icon(_iconForType(vehicle.type), color: accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: isDark
                                      ? AppColors.textPrimary
                                      : AppColors.textPrimaryLight,
                                ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${vehicle.licensePlate.toUpperCase()} · ${vehicle.year}',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: isDark
                                      ? AppColors.textSecondary
                                      : AppColors.textSecondaryLight,
                                ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: isDark ? Colors.white38 : Colors.black26,
                      size: 22,
                    ),
                  ],
                ),
                const Spacer(),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: accent.withValues(alpha: 0.1),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Text(
                        _typeLabel(vehicle.type),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                    if (vehicle.fuelType != null &&
                        vehicle.fuelType!.trim().isNotEmpty)
                      Text(
                        vehicle.fuelType!.trim(),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: isDark
                              ? AppColors.textSecondary
                              : AppColors.textSecondaryLight,
                        ),
                      ),
                    if (vehicle.color != null &&
                        vehicle.color!.trim().isNotEmpty)
                      Text(
                        vehicle.color!.trim(),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: isDark
                              ? AppColors.textSecondary
                              : AppColors.textSecondaryLight,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentBookingsSection extends StatelessWidget {
  final List<Booking> bookings;
  final List<Map<String, dynamic>> reviews;
  final String Function(String status) statusLabel;
  final String Function(String value) formatDate;
  final String Function(String value) formatTime;
  final VoidCallback onRefresh;

  const _RecentBookingsSection({
    required this.bookings,
    required this.reviews,
    required this.statusLabel,
    required this.formatDate,
    required this.formatTime,
    required this.onRefresh,
  });

  Future<void> _showReviewDialog(
    BuildContext context,
    Booking booking, {
    int initialRating = 5,
  }) async {
    final reviewService = ReviewService();
    final bookingReviews = reviews.where((r) {
      final bId = r['booking'];
      if (bId is String) return bId == booking.id;
      if (bId is Map) return bId['_id'] == booking.id;
      return false;
    }).toList();

    bool hasMerchantReview = bookingReviews.any(
      (r) => r['category'] == 'Merchant',
    );
    bool hasPlatformReview = bookingReviews.any(
      (r) => r['category'] == 'Platform',
    );
    bool isReviewLoading = false;

    int merchantRating = initialRating;
    int platformRating = initialRating;
    final merchantCommentController = TextEditingController();
    final platformCommentController = TextEditingController();

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final isDark = Theme.of(context).brightness == Brightness.dark;
            final isComplete = hasMerchantReview && hasPlatformReview;

            if (isComplete) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.check_circle_outline,
                      size: 64,
                      color: Colors.green,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Feedback Submitted',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Thank you for sharing your experience with us!',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: isDark ? Colors.white70 : Colors.black54,
                      ),
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: () => Navigator.pop(context),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primaryBlue,
                          foregroundColor: Colors.white,
                        ),
                        child: const Text('Close'),
                      ),
                    ),
                  ],
                ),
              );
            }

            return Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                16,
                16,
                16 + MediaQuery.of(context).viewInsets.bottom,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Rate your experience',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (!hasMerchantReview &&
                        booking.merchant != null &&
                        (booking.merchant!['_id'] != null ||
                            booking.merchant!['id'] != null)) ...[
                      Text(
                        'Service Center Rating',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(
                          5,
                          (i) => IconButton(
                            onPressed: () =>
                                setModalState(() => merchantRating = i + 1),
                            icon: Icon(
                              i < merchantRating
                                  ? Icons.star
                                  : Icons.star_border,
                              color: Colors.amber,
                              size: 32,
                            ),
                          ),
                        ),
                      ),
                      TextField(
                        controller: merchantCommentController,
                        maxLength: FormValidation.maxReviewCommentLength,
                        style: TextStyle(
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Share your thoughts about the service...',
                          hintStyle: TextStyle(
                            color: isDark ? Colors.white38 : Colors.black38,
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        maxLines: 2,
                      ),
                      const SizedBox(height: 24),
                    ],
                    if (!hasPlatformReview) ...[
                      Text(
                        'Platform Experience Rating',
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(
                          5,
                          (i) => IconButton(
                            onPressed: () =>
                                setModalState(() => platformRating = i + 1),
                            icon: Icon(
                              i < platformRating
                                  ? Icons.star
                                  : Icons.star_border,
                              color: Colors.amber,
                              size: 32,
                            ),
                          ),
                        ),
                      ),
                      TextField(
                        controller: platformCommentController,
                        maxLength: FormValidation.maxReviewCommentLength,
                        style: TextStyle(
                          color: isDark ? Colors.white : Colors.black87,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Share your thoughts about our app...',
                          hintStyle: TextStyle(
                            color: isDark ? Colors.white38 : Colors.black38,
                          ),
                          border: const OutlineInputBorder(),
                        ),
                        maxLines: 2,
                      ),
                      const SizedBox(height: 24),
                    ],
                    ElevatedButton(
                      onPressed: isReviewLoading
                          ? null
                          : () async {
                              final merchantComment =
                                  merchantCommentController.text.trim();
                              final platformComment =
                                  platformCommentController.text.trim();
                              final merchantCommentError =
                                  FormValidation.validateReviewComment(
                                merchantComment,
                              );
                              if (merchantCommentError != null) {
                                showTopSnackBar(
                                  SnackBar(content: Text(merchantCommentError)),
                                );
                                return;
                              }
                              final platformCommentError =
                                  FormValidation.validateReviewComment(
                                platformComment,
                              );
                              if (platformCommentError != null) {
                                showTopSnackBar(
                                  SnackBar(content: Text(platformCommentError)),
                                );
                                return;
                              }

                              setModalState(() => isReviewLoading = true);
                              try {
                                if (!hasMerchantReview &&
                                    booking.merchant != null &&
                                    (booking.merchant!['_id'] != null ||
                                        booking.merchant!['id'] != null)) {
                                  await reviewService.createReview(
                                    bookingId: booking.id,
                                    rating: merchantRating,
                                    comment: merchantComment,
                                    category: 'Merchant',
                                    targetId:
                                        booking.merchant!['_id'] ??
                                        booking.merchant!['id'],
                                  );
                                }
                                if (!hasPlatformReview) {
                                  await reviewService.createReview(
                                    bookingId: booking.id,
                                    rating: platformRating,
                                    comment: platformComment,
                                    category: 'Platform',
                                  );
                                }
                                if (context.mounted) {
                                  Navigator.pop(context);
                                  showTopSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Thank you for your feedback!',
                                      ),
                                    ),
                                  );
                                  onRefresh();
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  showTopSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Failed to submit review: $e',
                                      ),
                                    ),
                                  );
                                }
                              } finally {
                                setModalState(() => isReviewLoading = false);
                              }
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primaryBlue,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: isReviewLoading
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Text(
                              'Submit Review',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = bookings.take(3).toList();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Recent Services',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
            color: isDark ? AppColors.textPrimary : AppColors.textPrimaryLight,
          ),
        ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: Text(
                'No recent services found',
                style: TextStyle(
                  color: isDark
                      ? AppColors.textSecondary
                      : AppColors.textSecondaryLight,
                ),
              ),
            ),
          )
        else
          Column(
            children: items.map((b) {
              final serviceName = b.services.isNotEmpty
                  ? b.services.first.name
                  : 'Service';
              final vehicleLabel = b.vehicle != null
                  ? '${b.vehicle!.make} ${b.vehicle!.model}${b.vehicle!.variant != null && b.vehicle!.variant!.isNotEmpty ? ' ${b.vehicle!.variant}' : ''} • ${b.vehicle!.licensePlate}'
                  : '';

              final isDelivered =
                  b.status == 'DELIVERED' || b.status == 'COMPLETED';
              final isServiceCompleted = b.status == 'SERVICE_COMPLETED';
              final isCompleted = isDelivered || isServiceCompleted;

              // Find reviews for this booking
              final bookingReviews = reviews.where((r) {
                final bId = r['booking'];
                if (bId is String) return bId == b.id;
                if (bId is Map) {
                  final bidStr = (bId['_id'] ?? bId['id'])?.toString();
                  return bidStr == b.id;
                }
                return false;
              }).toList();

              final hasBeenReviewed = bookingReviews.isNotEmpty;
              final averageRating = hasBeenReviewed
                  ? bookingReviews
                            .map((r) => (r['rating'] as num).toDouble())
                            .reduce((a, b) => a + b) /
                        bookingReviews.length
                  : 0.0;

              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: InkWell(
                  onTap: () =>
                      Navigator.pushNamed(context, '/track', arguments: b.id),
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.backgroundSecondary
                          : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isDark
                            ? AppColors.borderColor
                            : AppColors.borderColorLight,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: isDark ? 0.4 : 0.05,
                          ),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Order #${b.orderNumber ?? b.id.substring(b.id.length - 6).toUpperCase()}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: isDark
                                    ? Colors.white54
                                    : Colors.grey[600],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: isDelivered
                                    ? const Color(0xFFDCFCE7)
                                    : (isServiceCompleted
                                          ? const Color(0xFFDBEAFE)
                                          : const Color(0xFFF1F5F9)),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                isDelivered
                                    ? 'Completed'
                                    : statusLabel(b.status),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: isDelivered
                                      ? const Color(0xFF166534)
                                      : (isServiceCompleted
                                            ? const Color(0xFF1E40AF)
                                            : const Color(0xFF475569)),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          serviceName,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: isDark
                                ? AppColors.textPrimary
                                : AppColors.textPrimaryLight,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          vehicleLabel,
                          style: TextStyle(
                            fontSize: 14,
                            color: isDark
                                ? AppColors.textSecondary
                                : Colors.grey[600],
                          ),
                        ),
                        if (isCompleted) ...[
                          const SizedBox(height: 14),
                          if (hasBeenReviewed)
                            Row(
                              children: [
                                ...List.generate(
                                  5,
                                  (index) => Icon(
                                    index < averageRating
                                        ? Icons.star
                                        : Icons.star_border,
                                    color: Colors.amber,
                                    size: 20,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'Feedback submitted',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isDark
                                        ? Colors.white54
                                        : Colors.black54,
                                  ),
                                ),
                              ],
                            )
                          else
                            Row(
                              children: [
                                ...List.generate(
                                  5,
                                  (index) => InkWell(
                                    onTap: () => _showReviewDialog(
                                      context,
                                      b,
                                      initialRating: index + 1,
                                    ),
                                    child: const Padding(
                                      padding: EdgeInsets.only(right: 6),
                                      child: Icon(
                                        Icons.star_border,
                                        color: Color(0xFFCBD5E1),
                                        size: 22,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Rate your service',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey[600],
                                    backgroundColor: isDark
                                        ? Colors.transparent
                                        : Colors.grey[200],
                                  ),
                                ),
                              ],
                            ),
                        ],
                        const SizedBox(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.access_time,
                                  size: 16,
                                  color: isDark
                                      ? Colors.white54
                                      : Colors.grey[400],
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${formatDate(b.date)} • ${formatTime(b.date)}',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: isDark
                                        ? Colors.white54
                                        : Colors.grey[600],
                                  ),
                                ),
                              ],
                            ),
                            Row(
                              children: [
                                Text(
                                  '\$${b.totalAmount.toStringAsFixed(0)}',
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                    color: AppColors.primaryBlue,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(
                                  Icons.chevron_right,
                                  size: 20,
                                  color: AppColors.primaryBlue,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
      ],
    );
  }
}

class _VehicleMiniCard extends StatefulWidget {
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _VehicleMiniCard({
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  State<_VehicleMiniCard> createState() => _VehicleMiniCardState();
}

class _VehicleMiniCardState extends State<_VehicleMiniCard> {
  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return GestureDetector(
      onTap: widget.onTap,
      child: Container(
        width: 190,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? AppColors.backgroundSecondary : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark ? AppColors.borderColor : AppColors.borderColorLight,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.05),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: isDark
                    ? AppColors.backgroundSurface
                    : const Color(0xFFEDE9FE),
                borderRadius: BorderRadius.circular(16),
              ),
              child: const Icon(
                Icons.directions_car_filled_outlined,
                color: Color(0xFF4F46E5),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                      color: isDark
                          ? AppColors.textPrimary
                          : const Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: isDark
                          ? AppColors.textSecondary
                          : const Color(0xFF64748B),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, color: Color(0xFF94A3B8)),
          ],
        ),
      ),
    );
  }
}

class _QuickServiceTile extends StatefulWidget {
  final String title;
  final VoidCallback onTap;

  const _QuickServiceTile({required this.title, required this.onTap});

  @override
  State<_QuickServiceTile> createState() => _QuickServiceTileState();
}

class _QuickServiceTileState extends State<_QuickServiceTile> {
  IconData _iconForTitle(String title) {
    final v = title.toLowerCase();
    if (v.contains('wash') || v.contains('polish') || v.contains('detail')) {
      return Icons.water_drop_rounded;
    }
    if (v.contains('battery') || v.contains('tire') || v.contains('tyre')) {
      return Icons.battery_charging_full_rounded;
    }
    if (v.contains('engine') || v.contains('repair')) {
      return Icons.settings_rounded;
    }
    if (v.contains('insurance') || v.contains('essentials')) {
      return Icons.shield_rounded;
    }
    return Icons.settings_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final icon = _iconForTitle(widget.title);
    return GestureDetector(
      onTap: widget.onTap,
      child: Container(
        width: 118,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? AppColors.backgroundSecondary : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isDark ? AppColors.borderColor : AppColors.borderColorLight,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.05),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: ShaderMask(
                  shaderCallback: (bounds) =>
                      AppStyles.primaryGradient.createShader(bounds),
                  child: Icon(icon, color: Colors.white, size: 28),
                ),
              ),
            ),
            const Spacer(),
            Text(
              toTitleCase(widget.title),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w900,
                color: isDark ? AppColors.textPrimary : const Color(0xFF0F172A),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GreetingHeader extends StatelessWidget {
  final String greeting;
  final String name;
  final String tagline;

  const _GreetingHeader({
    required this.greeting,
    required this.name,
    required this.tagline,
  });

  TextStyle _gradientStyle(
    BuildContext context, {
    required List<Color> colors,
    double size = 34,
    FontWeight weight = FontWeight.w900,
  }) {
    final base =
        Theme.of(context).textTheme.displaySmall ??
        const TextStyle(fontSize: 34, fontWeight: FontWeight.w900);
    final shader = LinearGradient(
      colors: colors,
    ).createShader(const Rect.fromLTWH(0, 0, 300, 60));
    return base.copyWith(
      fontSize: size,
      fontWeight: weight,
      foreground: Paint()..shader = shader,
      height: 1.05,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 10),
      decoration: BoxDecoration(
        color: isDark ? AppColors.backgroundSecondary : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? AppColors.borderColor : const Color(0xFFE2E8F0),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: isDark
                  ? AppColors.backgroundSurface
                  : const Color(0xFFEFF6FF),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Icon(
              Icons.waving_hand_outlined,
              color: Color(0xFF2563EB),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  greeting,
                  style: _gradientStyle(
                    context,
                    colors: isDark
                        ? const [
                            Color(0xFF6EE7B7),
                            Color(0xFF67E8F9),
                            Color(0xFF93C5FD),
                          ]
                        : const [
                            Color(0xFF34D399),
                            Color(0xFF22D3EE),
                            Color(0xFF60A5FA),
                          ],
                    size: 28,
                  ),
                ),
                Text(
                  name.isEmpty ? 'Guest' : name,
                  style: _gradientStyle(
                    context,
                    colors: isDark
                        ? const [Color(0xFFFBBF24), Color(0xFFF87171)]
                        : const [Color(0xFFF59E0B), Color(0xFFEF4444)],
                    size: 30,
                  ),
                ),
                Container(
                  margin: const EdgeInsets.only(top: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: isDark
                          ? [const Color(0xFF1E293B), const Color(0xFF334155)]
                          : [const Color(0xFFE0F2FE), const Color(0xFFFCE7F3)],
                    ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isDark
                          ? AppColors.borderColor
                          : const Color(0xFFE2E8F0),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: const Color(0xFF22C55E),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        tagline,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: isDark
                              ? Colors.white
                              : const Color(0xFF0F172A),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
