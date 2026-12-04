import Booking from '../models/Booking.js';
import User from '../models/User.js';
import Vehicle from '../models/Vehicle.js';
import axios from 'axios';
import { getIO } from '../socket.js';
import { sendPushToUser } from '../utils/pushService.js';
import { trySendLiveTrackingPush } from '../utils/liveTrackingPush.js';

// In-memory throttle to avoid spamming staff-reached notifications
const lastStaffReachedNotifyAt = new Map(); // bookingId -> timestamp(ms)

const STAFF_REACHED_RADIUS_M = 100;
const STAFF_REACHED_THROTTLE_MS = 10 * 60 * 1000; // once per booking per 10 min
/** Staff en route to customer to pick up the vehicle */
const PICKUP_APPROACH_STATUSES = ['ASSIGNED', 'ACCEPTED', 'PICKUP_BATTERY_TIRE'];

const haversineMeters = (lat1, lon1, lat2, lon2) => {
  const toRad = (v) => (v * Math.PI) / 180;
  const R = 6371000; // meters
  const dLat = toRad(lat2 - lat1);
  const dLon = toRad(lon2 - lon1);
  const a =
    Math.sin(dLat / 2) * Math.sin(dLat / 2) +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) *
    Math.sin(dLon / 2) * Math.sin(dLon / 2);
  const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  return R * c;
};

// @desc    Get live locations of all active assets
// @route   GET /api/tracking
// @access  Private/Admin
export const getLiveLocations = async (req, res) => {
  try {
    // 1. Fetch active staff (Drivers/Technicians) - Also include Admins who are online
    const activeStaff = await User.find({
      $or: [
        { role: 'staff' },
        { role: 'admin', isOnline: true }
      ],
      status: { $ne: 'Inactive' }
    }).select('name role subRole location phone email isOnline lastSeen').lean();

    // Enrich staff with active booking info
    const staffIds = activeStaff.map(s => s._id);
    const activeBookings = await Booking.find({
      $or: [
        { pickupDriver: { $in: staffIds } },
        { technician: { $in: staffIds } }
      ],
      status: { $nin: ['CANCELLED', 'DELIVERED', 'COMPLETED'] }
    }).select('location status date pickupDriver technician').lean();

    const staffWithJobs = activeStaff.map(staff => {
      const activeBooking = activeBookings.find(b => 
        (b.pickupDriver && b.pickupDriver.toString() === staff._id.toString()) ||
        (b.technician && b.technician.toString() === staff._id.toString())
      );
      return { ...staff, currentJob: activeBooking || null };
    });

    // 2. Fetch active vehicles (On Route)
    const activeVehicles = await Vehicle.find({
      status: { $in: ['On Route', 'In Service'] },
      'location.lat': { $exists: true }
    }).select('make model licensePlate status location type user').populate('user', 'name').lean();

    // 3. Fetch merchants (Fetch all, regardless of open status)
    const activeMerchants = await User.find({
      role: 'merchant'
    }).select('name role location phone email isOnline lastSeen isShopOpen category').lean();

    res.json({
      staff: staffWithJobs,
      vehicles: activeVehicles,
      merchants: activeMerchants,
      timestamp: new Date()
    });
  } catch (error) {
    res.status(500).json({ message: error.message });
  }
};

// @desc    Get ETA and distance between two coordinates
// @route   GET /api/tracking/eta?originLat=&originLng=&destLat=&destLng=
// @access  Private
export const getETA = async (req, res) => {
  try {
    const originLat = parseFloat(req.query.originLat);
    const originLng = parseFloat(req.query.originLng);
    const destLat = parseFloat(req.query.destLat);
    const destLng = parseFloat(req.query.destLng);

    if (
      [originLat, originLng, destLat, destLng].some(
        (v) => typeof v !== 'number' || Number.isNaN(v)
      )
    ) {
      return res.status(400).json({ message: 'Invalid coordinates' });
    }

    // OSRM
    try {
      const url = `https://router.project-osrm.org/route/v1/driving/${originLng},${originLat};${destLng},${destLat}?overview=false`;
      const { data } = await axios.get(url);
      const route = data?.routes?.[0];
      if (!route) {
        return res.status(502).json({ message: 'Routing service unavailable' });
      }
      const durationSec = Math.round(route.duration || 0);
      const distanceMeters = Math.round(route.distance || 0);
      const minutes = Math.max(1, Math.round(durationSec / 60));
      const km = Math.round((distanceMeters / 1000) * 10) / 10;
      const textDuration = `${minutes} min`;
      const textDistance = `${km} km`;
      const arrival = new Date(Date.now() + durationSec * 1000);
      return res.json({
        provider: 'osrm',
        durationSec,
        distanceMeters,
        textDuration,
        textDistance,
        arrivalTimeIso: arrival.toISOString(),
      });
    } catch (e) {
      return res.status(502).json({ message: 'Routing lookup failed' });
    }
  } catch (error) {
    
    return res.status(500).json({ message: error.message, stack: error.stack });
  }
};

// @desc    Update location for a user (Staff/Merchant)
// @route   PUT /api/tracking/user
// @access  Private (Staff/Admin/Merchant)
export const updateUserLocation = async (req, res) => {
  let { lat, lng, address, bookingId } = req.body;
  
  // Convert strings to numbers if necessary
  if (typeof lat === 'string') lat = parseFloat(lat);
  if (typeof lng === 'string') lng = parseFloat(lng);

  try {
    if (!req.user || !req.user._id) {
      return res.status(401).json({ message: 'User not authenticated' });
    }

    const user = await User.findById(req.user._id);
    // Live GPS is saved for staff only (merchant = saved shop location).
    if (user && user.role !== 'staff') {
      return res.json({ ignored: true, reason: 'Live location is only tracked for staff' });
    }
    if (user) {
      const isLatValid = typeof lat === 'number' && !isNaN(lat);
      const isLngValid = typeof lng === 'number' && !isNaN(lng);

      // Preserve existing location data if not provided or invalid
      user.location = {
        ...user.location,
        lat: isLatValid ? lat : user.location?.lat,
        lng: isLngValid ? lng : user.location?.lng,
        address: address || user.location?.address,
        updatedAt: Date.now()
      };
      
      // Update GeoJSON field for geospatial queries
      if (isLatValid && isLngValid) {
        user.geo = {
          type: 'Point',
          coordinates: [lng, lat]
        };
      }

      // Mark as online when updating location
      user.isOnline = true;
      user.lastSeen = Date.now();

      await user.save();

      

      try {
        const io = getIO();
        // Broadcast to admin map
        io.to('admin').emit('liveLocation', {
          userId: user._id,
          role: user.role,
          subRole: user.subRole,
          lat: lat ?? user.location?.lat,
          lng: lng ?? user.location?.lng,
          timestamp: new Date().toISOString()
        });
        // Forward to booking room if provided so customer/merchant UIs update in real-time
        if (bookingId) {
          io.to(`booking_${bookingId}`).emit('liveLocation', {
            userId: user._id,
            role: user.role,
            subRole: user.subRole,
            lat: lat ?? user.location?.lat,
            lng: lng ?? user.location?.lng,
            timestamp: new Date().toISOString()
          });

          try {
            // Staff reached location (~100m) while approaching customer for vehicle pickup
            const booking = await Booking.findById(bookingId)
              .select('user location status pickupDriver technician carWash orderNumber')
              .populate('user', '_id');
            const bLoc = booking?.location;
            const bLat = typeof bLoc === 'object' ? bLoc?.lat : null;
            const bLng = typeof bLoc === 'object' ? bLoc?.lng : null;
            if (booking && bLat && bLng && isLatValid && isLngValid) {
              const staffLat = lat ?? user.location?.lat;
              const staffLng = lng ?? user.location?.lng;
              const d = haversineMeters(staffLat, staffLng, bLat, bLng);
              const status = (booking.status || '').toUpperCase();
              const sid = String(req.user._id);
              const isAssignedStaff =
                (booking.pickupDriver && String(booking.pickupDriver) === sid) ||
                (booking.technician && String(booking.technician) === sid) ||
                (booking.carWash?.staffAssigned &&
                  String(booking.carWash.staffAssigned) === sid);
              const lastSent =
                lastStaffReachedNotifyAt.get(String(bookingId)) || 0;
              if (
                isAssignedStaff &&
                PICKUP_APPROACH_STATUSES.includes(status) &&
                d <= STAFF_REACHED_RADIUS_M &&
                Date.now() - lastSent > STAFF_REACHED_THROTTLE_MS
              ) {
                const distanceM = Math.round(d);
                io.to(`booking_${bookingId}`).emit('nearbyStaff', {
                  bookingId: String(bookingId),
                  distanceMeters: distanceM,
                  timestamp: new Date().toISOString(),
                });
                if (booking.user?._id) {
                  const orderRef =
                    booking.orderNumber ||
                    String(bookingId).slice(-6).toUpperCase();
                  const pushBody =
                    distanceM < 30
                      ? `Your assigned staff has arrived near your location to pick up your vehicle (booking #${orderRef}). Please keep your vehicle ready for handover.`
                      : `Your assigned staff is about ${distanceM} m away and will arrive shortly to pick up your vehicle (booking #${orderRef}). Please keep your vehicle ready.`;
                  await sendPushToUser(
                    booking.user._id,
                    'Staff reached location',
                    pushBody,
                    {
                      type: 'staff_reached_location',
                      bookingId: String(bookingId),
                      distanceMeters: String(distanceM),
                      phase: 'pickup',
                    },
                    'staff_reached_location'
                  );
                }
                lastStaffReachedNotifyAt.set(String(bookingId), Date.now());
              }
            }

            // Uber-style live distance + progress (throttled data push → local notification on device)
            if (booking && isLatValid && isLngValid) {
              await trySendLiveTrackingPush({
                bookingId,
                staffId: req.user._id,
                staffLat: lat ?? user.location?.lat,
                staffLng: lng ?? user.location?.lng,
                bookingLean: booking,
              });
            }
          } catch (e) {
            
          }
        }
        // Also emit status heartbeat for online indicator
        io.to('admin').emit('userStatusUpdate', {
          userId: user._id,
          isOnline: true,
          lastSeen: user.lastSeen
        });
      } catch (e) {
        
      }

      res.json({ message: 'Location updated', location: user.location });
    } else {
      res.status(404).json({ message: 'User not found' });
    }
  } catch (error) {
    res.status(500).json({ message: error.message });
  }
};

// @desc    Update location for a vehicle
// @route   PUT /api/tracking/vehicle/:id
// @access  Private (Staff/Admin)
export const updateVehicleLocation = async (req, res) => {
  const { lat, lng } = req.body;
  
  try {
    const vehicle = await Vehicle.findById(req.params.id);
    if (vehicle) {
      vehicle.location = {
        lat,
        lng,
        address: req.body.address, // Optional
        updatedAt: Date.now()
      };
      
      // Update GeoJSON field
      if (lat && lng) {
        vehicle.geo = {
          type: 'Point',
          coordinates: [lng, lat]
        };
      }

      await vehicle.save();

      // Emit liveLocation event for real-time map update
      try {
        const io = getIO();
        io.to('admin').emit('liveLocation', {
          vehicleId: vehicle._id,
          licensePlate: vehicle.licensePlate,
          lat: vehicle.location.lat,
          lng: vehicle.location.lng,
          status: vehicle.status,
          timestamp: new Date().toISOString()
        });
      } catch (err) {
        
      }

      res.json({ message: 'Vehicle location updated' });
    } else {
      res.status(404).json({ message: 'Vehicle not found' });
    }
  } catch (error) {
    res.status(500).json({ message: error.message });
  }
};

// @desc    Reverse geocode via Nominatim (proxied to avoid CORS)
// @route   GET /api/tracking/reverse?lat=&lng=
// @access  Private
export const reverseGeocode = async (req, res) => {
  try {
    const lat = parseFloat(req.query.lat);
    const lng = parseFloat(req.query.lng);
    if ([lat, lng].some((v) => typeof v !== 'number' || Number.isNaN(v))) {
      return res.status(400).json({ message: 'Invalid coordinates' });
    }
    const { data } = await axios.get('https://nominatim.openstreetmap.org/reverse', {
      params: {
        format: 'json',
        lat,
        lon: lng,
        addressdetails: 1,
      },
      headers: {
        'User-Agent': 'Carzzi/1.0 (support@carzzi.local)',
        'Accept-Language': 'en',
        'Referer': 'https://carzzi.local',
      },
      timeout: 8000,
    });
    return res.json(data);
  } catch (error) {
    const status = error?.response?.status || 500;
    return res.status(status).json({ message: 'Reverse geocoding failed' });
  }
};

// @desc    Search geocode via Nominatim (proxied to avoid CORS)
// @route   GET /api/tracking/search?q=&limit=&countrycodes= (defaults: in)
// @access  Private
export const searchGeocode = async (req, res) => {
  try {
    const q = (req.query.q || '').toString().trim();
    if (!q) return res.status(400).json({ message: 'Missing query' });
    const limit = parseInt(req.query.limit, 10) || 5;
    const countrycodes = (req.query.countrycodes || 'in').toString();
    const { data } = await axios.get('https://nominatim.openstreetmap.org/search', {
      params: {
        format: 'json',
        q,
        limit,
        countrycodes,
      },
      headers: {
        'User-Agent': 'Carzzi/1.0 (support@carzzi.local)',
        'Accept-Language': 'en',
        'Referer': 'https://carzzi.local',
      },
      timeout: 8000,
    });
    return res.json(data);
  } catch (error) {
    const status = error?.response?.status || 500;
    return res.status(status).json({ message: 'Search geocoding failed' });
  }
};

/** Server-side only — never sent to the browser. Set in backend/.env. */
const resolveGooglePlacesApiKey = () => {
  const key = process.env.GOOGLE_PLACES_API_KEY?.trim();
  if (!key) {
    throw new Error(
      'GOOGLE_PLACES_API_KEY is not set in backend/.env — get a key at ' +
        'https://console.cloud.google.com/apis/credentials with the Places API enabled.'
    );
  }
  return key;
};

// @desc    Place search predictions via Google Places Autocomplete (proxied
//          so the API key stays server-side, out of the browser bundle).
// @route   GET /api/tracking/places-autocomplete?q=&sessiontoken=
// @access  Private
export const placesAutocomplete = async (req, res) => {
  try {
    const input = (req.query.q || '').toString().trim();
    if (!input) return res.status(400).json({ message: 'Missing query' });
    const sessiontoken = (req.query.sessiontoken || '').toString();
    const lat = parseFloat(req.query.lat);
    const lng = parseFloat(req.query.lng);
    const hasNear = Number.isFinite(lat) && Number.isFinite(lng);

    const { data } = await axios.get(
      'https://maps.googleapis.com/maps/api/place/autocomplete/json',
      {
        params: {
          input,
          key: resolveGooglePlacesApiKey(),
          sessiontoken: sessiontoken || undefined,
          location: hasNear ? `${lat},${lng}` : undefined,
          radius: hasNear ? 50000 : undefined,
        },
        timeout: 8000,
      }
    );

    if (data?.status && data.status !== 'OK' && data.status !== 'ZERO_RESULTS') {
      console.warn('[Places] autocomplete status=%s message=%s', data.status, data.error_message);
      return res.status(502).json({ message: data.error_message || data.status });
    }

    return res.json({ predictions: data?.predictions || [] });
  } catch (error) {
    const status = error?.response?.status || 500;
    return res.status(status).json({ message: error.message || 'Place search failed' });
  }
};

// @desc    Resolve a place_id (from placesAutocomplete) to lat/lng +
//          formatted address via Google Place Details.
// @route   GET /api/tracking/place-details?place_id=&sessiontoken=
// @access  Private
export const placeDetails = async (req, res) => {
  try {
    const placeId = (req.query.place_id || '').toString().trim();
    if (!placeId) return res.status(400).json({ message: 'Missing place_id' });
    const sessiontoken = (req.query.sessiontoken || '').toString();

    const { data } = await axios.get(
      'https://maps.googleapis.com/maps/api/place/details/json',
      {
        params: {
          place_id: placeId,
          key: resolveGooglePlacesApiKey(),
          sessiontoken: sessiontoken || undefined,
          fields: 'geometry,formatted_address,name',
        },
        timeout: 8000,
      }
    );

    if (data?.status !== 'OK') {
      console.warn('[Places] details status=%s message=%s', data?.status, data?.error_message);
      return res.status(502).json({ message: data?.error_message || data?.status });
    }

    const result = data.result || {};
    const location = result.geometry?.location;
    if (!location) return res.status(502).json({ message: 'No location in place details' });

    const name = result.name;
    const formatted = result.formatted_address;
    const address =
      name && formatted && !formatted.startsWith(name) ? `${name}, ${formatted}` : formatted || name || '';

    return res.json({ lat: location.lat, lng: location.lng, address });
  } catch (error) {
    const status = error?.response?.status || 500;
    return res.status(status).json({ message: error.message || 'Place details failed' });
  }
};

