import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:http/http.dart' as http;
import 'package:geolocator/geolocator.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_background/flutter_background.dart' as fb;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'config.dart';
import 'package:flutter/services.dart';

class MapScreen extends StatefulWidget {
  final String day;
  final List<Map<String, dynamic>> locations;
  // For reporting purposes:
  final String truckName; // Only truck name (without plate) will be used.
  final String truckId;   // The truck's Firebase key.

  const MapScreen({
    Key? key,
    required this.day,
    required this.locations,
    required this.truckName,
    required this.truckId,
  }) : super(key: key);

  @override
  _MapScreenState createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  List<LatLng> routePoints = [];
  bool isTracking = false;
  StreamSubscription<Position>? _positionStreamSubscription;
  LatLng? currentLocation; // Latest location for the custom marker.

  // Travel Timer variables.
  Timer? _travelTimer;
  Duration travelDuration = Duration.zero;
  bool isTraveling = false;
  double? startupFuel;

  // For distance traveled during travel mode.
  double _metersTraveled = 0.0;
  LatLng? _lastTravelLocation;

  // Routing variables.
  bool isRoutingStarted = false;
  // Use a mutable list for marker display and manual removal.
  late List<Map<String, dynamic>> _displayLocations;
  List<List<LatLng>> alternativeRoutes = [];

  // Loading flags for buttons.
  bool _isGpsLoading = false;
  bool _isTravelLoading = false;
  bool _isRouteLoading = false;

  // Reverse geocoding location name.
  String _locationName = "Loading Current Location...";

  // Holds the target location when dynamic routing is initiated.
  LatLng? _targetLocation;
  // Holds the target location name from the schedule database.
  String? _targetLocationName;

  final MapController _mapController = MapController();

  @override
  void initState() {
    super.initState();
    _initBackgroundExecution();
    _displayLocations = List<Map<String, dynamic>>.from(widget.locations);
    // On startup, if there are at least two markers, display the full route.
    _initRoute();
  }

  /// Checks if there is an active internet connection.
  Future<bool> _checkConnectivity() async {
    // connectivity_plus now returns a list of ConnectivityResults.
    List<ConnectivityResult> results = await Connectivity().checkConnectivity();
    // Consider connectivity available if at least one result is not "none".
    return results.any((result) => result != ConnectivityResult.none);
  }

  /// If there are at least two destinations and connectivity is available,
  /// fetch the full route connecting all markers.
  void _initRoute() async {
    if (_displayLocations.length >= 2) {
      bool connected = await _checkConnectivity();
      if (connected) {
        await _fetchRoute();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("No data connection. Cannot fetch full route.")),
        );
      }
    }
  }

  Future<void> _initBackgroundExecution() async {
    final androidConfig = fb.FlutterBackgroundAndroidConfig(
      notificationTitle: "Hakot Driver App",
      notificationText: "Tracking location and travel time in background",
      notificationIcon: fb.AndroidResource(name: 'ic_launcher', defType: 'mipmap'),
    );
    bool initialized = await fb.FlutterBackground.initialize(androidConfig: androidConfig);
    print("Background execution initialized: $initialized");
  }

  /// Uses ORS reverse geocode to update _locationName.
  Future<void> _updateLocationName() async {
    if (currentLocation != null) {
      if (!await _checkConnectivity()) {
        setState(() {
          _locationName = "No data connection";
        });
        return;
      }
      try {
        final url =
            "https://api.openrouteservice.org/geocode/reverse?api_key=$openRouteServiceApiKey&point.lat=${currentLocation!.latitude}&point.lon=${currentLocation!.longitude}&size=1";
        final response = await http.get(Uri.parse(url));
        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          if (data["features"] != null && data["features"].isNotEmpty) {
            String label = data["features"][0]["properties"]["label"] ?? "Unknown location";
            setState(() {
              _locationName = label;
            });
          } else {
            setState(() {
              _locationName = "Unknown location";
            });
          }
        } else {
          setState(() {
            _locationName = "Unknown location";
          });
        }
      } catch (e) {
        setState(() {
          _locationName = "Error retrieving location";
        });
      }
    }
  }

  String _formatDuration(Duration d) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60);
    final seconds = d.inSeconds.remainder(60);
    if (hours > 0) {
      return "${twoDigits(hours)}:${twoDigits(minutes)}:${twoDigits(seconds)}";
    } else {
      return "${twoDigits(minutes)}:${twoDigits(seconds)}";
    }
  }

  int _getNearestDestinationIndex(
      LatLng current, List<Map<String, dynamic>> destinations) {
    if (destinations.isEmpty) return -1;
    int nearestIndex = 0;
    double nearestDistance = Distance().as(
      LengthUnit.Meter,
      current,
      LatLng(
        destinations[0]['latitude'] as double,
        destinations[0]['longitude'] as double,
      ),
    );
    for (int i = 1; i < destinations.length; i++) {
      double d = Distance().as(
        LengthUnit.Meter,
        current,
        LatLng(
          destinations[i]['latitude'] as double,
          destinations[i]['longitude'] as double,
        ),
      );
      if (d < nearestDistance) {
        nearestDistance = d;
        nearestIndex = i;
      }
    }
    return nearestIndex;
  }

  /// Fetches the full route (connecting all markers) using ORS Directions V2.
  Future<void> _fetchRoute() async {
    if (!await _checkConnectivity()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text("No data connection. Please check your network.")));
      return;
    }
    List<List<double>> coordinates = _displayLocations.map((location) {
      return [location['longitude'] as double, location['latitude'] as double];
    }).toList();

    final url = Uri.parse(
        'https://api.openrouteservice.org/v2/directions/driving-car/geojson');
    final body = jsonEncode({'coordinates': coordinates});
    try {
      final response = await http.post(
        url,
        headers: {
          'Authorization': openRouteServiceApiKey,
          'Content-Type': 'application/json',
        },
        body: body,
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['features'] != null && data['features'].isNotEmpty) {
          final geometry = data['features'][0]['geometry'];
          if (geometry != null &&
              geometry['type'] == 'LineString' &&
              geometry['coordinates'] is List) {
            List<dynamic> coords = geometry['coordinates'];
            List<LatLng> points = coords.map<LatLng>((coord) {
              return LatLng(coord[1] as double, coord[0] as double);
            }).toList();
            setState(() {
              routePoints = points;
            });
          }
        }
      } else {
        print('OpenRouteService error: ${response.statusCode} ${response.body}');
      }
    } catch (e) {
      print("Error fetching route: $e");
    }
  }

  /// Updates the dynamic route from currentLocation to a destination using ORS.
  Future<void> _updateDynamicRoute(LatLng start, LatLng destination) async {
    if (!await _checkConnectivity()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text("No data connection. Please check your network.")));
      return;
    }
    final url = Uri.parse(
        'https://api.openrouteservice.org/v2/directions/driving-car/geojson');
    Map<String, dynamic> bodyMap = {
      "coordinates": [
        [start.longitude, start.latitude],
        [destination.longitude, destination.latitude]
      ],
      "preference": "shortest",
      "alternative_routes": {"share_factor": 0.6, "target_count": 3}
    };
    final body = jsonEncode(bodyMap);
    try {
      final response = await http.post(
        url,
        headers: {
          'Authorization': openRouteServiceApiKey,
          'Content-Type': 'application/json',
        },
        body: body,
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['features'] != null && data['features'].isNotEmpty) {
          final geometry = data['features'][0]['geometry'];
          if (geometry != null &&
              geometry['type'] == 'LineString' &&
              geometry['coordinates'] is List) {
            List<dynamic> coords = geometry['coordinates'];
            List<LatLng> mainRoute = coords.map<LatLng>((coord) {
              return LatLng(coord[1] as double, coord[0] as double);
            }).toList();
            setState(() {
              routePoints = mainRoute;
            });
          }
          if (data['features'].length > 1) {
            List<List<LatLng>> alternatives = [];
            for (int i = 1; i < data['features'].length; i++) {
              final altGeometry = data['features'][i]['geometry'];
              if (altGeometry != null &&
                  altGeometry['type'] == 'LineString' &&
                  altGeometry['coordinates'] is List) {
                List<dynamic> altCoords = altGeometry['coordinates'];
                List<LatLng> altRoute = altCoords.map<LatLng>((coord) {
                  return LatLng(coord[1] as double, coord[0] as double);
                }).toList();
                alternatives.add(altRoute);
              }
            }
            setState(() {
              alternativeRoutes = alternatives;
            });
          } else {
            setState(() {
              alternativeRoutes = [];
            });
          }
        }
      } else {
        print('OpenRouteService error: ${response.statusCode} ${response.body}');
      }
    } catch (e) {
      print("Error fetching dynamic route: $e");
    }
  }

  /// Modified _toggleRouting() now turns on GPS and triggers start travel if not active.
  Future<void> _toggleRouting() async {
    setState(() {
      _isRouteLoading = true;
    });

    // If GPS is not active, automatically turn it on.
    if (!isTracking) {
      await _toggleGPSTracking();
      // Optionally, wait a bit for currentLocation to become available.
      await Future.delayed(const Duration(seconds: 2));
    }

    if (isRoutingStarted) {
      // Stop routing: clear route lines and target destination.
      setState(() {
        isRoutingStarted = false;
        routePoints = [];
        alternativeRoutes = [];
        _targetLocation = null;
        _targetLocationName = null;
      });
    } else {
      if (currentLocation == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Current location not available.")),
        );
      } else if (_displayLocations.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("No destinations available.")),
        );
      } else {
        setState(() {
          isRoutingStarted = true;
        });
        int nearestIndex = _getNearestDestinationIndex(currentLocation!, _displayLocations);
        Map<String, dynamic> nextDest = _displayLocations[nearestIndex];
        LatLng destination = LatLng(
          nextDest['latitude'] as double,
          nextDest['longitude'] as double,
        );
        setState(() {
          _targetLocation = destination;
          _targetLocationName = nextDest["name"] ?? "Unknown Destination";
        });
        await _updateDynamicRoute(currentLocation!, destination);
        // Also trigger start travel automatically if not already traveling.
        if (!isTraveling) {
          await _startTravel();
        }
      }
    }
    setState(() {
      _isRouteLoading = false;
    });
  }

  Future<void> _toggleGPSTracking() async {
    setState(() {
      _isGpsLoading = true;
    });
    try {
      if (isTracking) {
        await _positionStreamSubscription?.cancel();
        await fb.FlutterBackground.disableBackgroundExecution();
        setState(() {
          isTracking = false;
          currentLocation = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Location turned OFF")),
        );
      } else {
        LocationPermission permission = await Geolocator.checkPermission();
        if (permission == LocationPermission.denied ||
            permission == LocationPermission.deniedForever) {
          permission = await Geolocator.requestPermission();
          if (permission != LocationPermission.whileInUse &&
              permission != LocationPermission.always) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text("Location permission not granted")),
            );
            return;
          }
        }
        await fb.FlutterBackground.enableBackgroundExecution();
        _positionStreamSubscription = Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 10,
          ),
        ).listen((Position position) async {
          setState(() {
            currentLocation = LatLng(position.latitude, position.longitude);
          });
          _updateLocationName();
          if (isRoutingStarted && currentLocation != null) {
            _mapController.move(currentLocation!, _mapController.zoom);
          }
          DatabaseReference truckRef = FirebaseDatabase.instance
              .ref()
              .child('trucks')
              .child(widget.truckId);
          truckRef.update({
            'truckCurrentLocation': {
              'latitude': position.latitude,
              'longitude': position.longitude,
            },
          });
          if (isTraveling && currentLocation != null) {
            if (_lastTravelLocation != null) {
              double d = Distance().as(LengthUnit.Meter, _lastTravelLocation!, currentLocation!);
              setState(() {
                _metersTraveled += d;
              });
            }
            _lastTravelLocation = currentLocation;
          }
          if (isRoutingStarted && _displayLocations.isNotEmpty && currentLocation != null) {
            int nearestIndex = _getNearestDestinationIndex(currentLocation!, _displayLocations);
            Map<String, dynamic> nearestDest = _displayLocations[nearestIndex];
            LatLng destLatLng = LatLng(
              nearestDest['latitude'] as double,
              nearestDest['longitude'] as double,
            );
            double distance = Distance().as(LengthUnit.Meter, currentLocation!, destLatLng);
            if (distance < 50) {
              setState(() {
                _displayLocations.removeAt(nearestIndex);
              });
              // When a marker is removed, re-run the route:
              if (!isRoutingStarted && _displayLocations.length >= 2) {
                await _fetchRoute();
              } else if (isRoutingStarted && currentLocation != null) {
                if (_displayLocations.isNotEmpty) {
                  int newNearestIndex = _getNearestDestinationIndex(currentLocation!, _displayLocations);
                  Map<String, dynamic> newDest = _displayLocations[newNearestIndex];
                  LatLng newDestLatLng = LatLng(
                    newDest['latitude'] as double,
                    newDest['longitude'] as double,
                  );
                  setState(() {
                    _targetLocation = newDestLatLng;
                    _targetLocationName = newDest["name"] ?? "Unknown Destination";
                  });
                  await _updateDynamicRoute(currentLocation!, newDestLatLng);
                } else {
                  setState(() {
                    isRoutingStarted = false;
                    routePoints = [];
                    alternativeRoutes = [];
                    _targetLocation = null;
                    _targetLocationName = null;
                  });
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text("All destinations reached.")),
                  );
                }
              }
            }
          }
        });
        setState(() {
          isTracking = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Location turned ON")),
        );
      }
    } catch (e) {
      print("Error in GPS tracking: $e");
    } finally {
      setState(() {
        _isGpsLoading = false;
      });
    }
  }

  Future<void> _startTravel() async {
    setState(() {
      _isTravelLoading = true;
    });
    double? fuel = await _showFuelDialog("Enter Startup Fuel (liters)");
    if (fuel == null) {
      setState(() {
        _isTravelLoading = false;
      });
      return;
    }
    startupFuel = fuel;
    await fb.FlutterBackground.enableBackgroundExecution();
    setState(() {
      isTraveling = true;
      travelDuration = Duration.zero;
      _metersTraveled = 0;
      _lastTravelLocation = currentLocation;
    });
    _travelTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() {
        travelDuration += const Duration(seconds: 1);
      });
    });
    setState(() {
      _isTravelLoading = false;
    });
  }

  Future<void> _stopTravel() async {
    _travelTimer?.cancel();
    setState(() {
      isTraveling = false;
    });
    await fb.FlutterBackground.disableBackgroundExecution();
    double? remainingFuel = await _showFuelDialog("Enter Remaining Fuel (liters)");
    if (remainingFuel == null) return;
    double? disposedWeight = await _showWeightDialog("Enter Total Weight of Disposed Trash (kg)");
    if (disposedWeight == null) return;
    double fuelUsed = (startupFuel ?? 0) - remainingFuel;
    double kilometersTraveled = _metersTraveled / 1000;
    Map<String, dynamic> report = {
      'truckName': widget.truckName.split(' - ').first,
      'date': DateTime.now().toIso8601String(),
      'timeTravel': travelDuration.inSeconds,
      'fuelUsed': fuelUsed,
      'disposedTrashWeight': disposedWeight,
      'kilometersTraveled': kilometersTraveled,
    };

    DatabaseReference reportsRef = FirebaseDatabase.instance
        .ref()
        .child('reports')
        .child('truckusagedata');
    await reportsRef.push().set(report);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Travel report submitted")),
    );
  }

  Future<double?> _showFuelDialog(String title) async {
    TextEditingController controller = TextEditingController();
    double? result;
    await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(title),
          content: TextField(
            controller: controller,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*$')),
            ],
            decoration: const InputDecoration(hintText: "Enter value"),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(context);
              },
              child: const Text("Cancel"),
            ),
            TextButton(
              onPressed: () {
                if (controller.text.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text("Please enter a value.")),
                  );
                  return;
                }
                result = double.tryParse(controller.text);
                Navigator.pop(context);
              },
              child: const Text("OK"),
            ),
          ],
        );
      },
    );
    return result;
  }

  Future<double?> _showWeightDialog(String title) async {
    TextEditingController controller = TextEditingController();
    double? result;
    await showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(title),
          content: TextField(
            controller: controller,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*$')),
            ],
            decoration: const InputDecoration(hintText: "Enter value"),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(context);
              },
              child: const Text("Cancel"),
            ),
            TextButton(
              onPressed: () {
                if (controller.text.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text("Please enter a value.")),
                  );
                  return;
                }
                result = double.tryParse(controller.text);
                Navigator.pop(context);
              },
              child: const Text("OK"),
            ),
          ],
        );
      },
    );
    return result;
  }

  void _recenterMap() {
    if (currentLocation != null) {
      _mapController.move(currentLocation!, 16.0);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Current location not available")),
      );
    }
  }

  @override
  void dispose() {
    _positionStreamSubscription?.cancel();
    _travelTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final screenHeight = MediaQuery.of(context).size.height;

    // Generate markers from _displayLocations with manual removal.
    List<Marker> markers = _displayLocations.map<Marker>((location) {
      return Marker(
        point: LatLng(
          location['latitude'] as double,
          location['longitude'] as double,
        ),
        width: 40,
        height: 40,
        child: GestureDetector(
          onLongPress: () async {
            // Remove the marker from the list.
            setState(() {
              _displayLocations.remove(location);
            });
            // Re-run the route update:
            // If dynamic routing is not active, update the full route.
            if (!isRoutingStarted && _displayLocations.length >= 2) {
              await _fetchRoute();
            }
            // If dynamic routing is active, update the destination route.
            if (isRoutingStarted) {
              if (_displayLocations.isNotEmpty && currentLocation != null) {
                int nearestIndex = _getNearestDestinationIndex(currentLocation!, _displayLocations);
                Map<String, dynamic> newDest = _displayLocations[nearestIndex];
                LatLng newDestLatLng = LatLng(
                  newDest['latitude'] as double,
                  newDest['longitude'] as double,
                );
                setState(() {
                  _targetLocation = newDestLatLng;
                  _targetLocationName = newDest["name"] ?? "Unknown Destination";
                });
                await _updateDynamicRoute(currentLocation!, newDestLatLng);
              } else {
                setState(() {
                  isRoutingStarted = false;
                  routePoints = [];
                  alternativeRoutes = [];
                  _targetLocation = null;
                  _targetLocationName = null;
                });
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text("All destinations reached.")),
                );
              }
            }
          },
          child: const Icon(
            Icons.location_pin,
            color: Colors.red,
            size: 40,
          ),
        ),
      );
    }).toList();

    if (currentLocation != null) {
      markers.add(
        Marker(
          point: currentLocation!,
          width: 50,
          height: 50,
          child: Image.asset(
            'assets/images/garbage-truck.png',
            fit: BoxFit.contain,
          ),
        ),
      );
    }

    return WillPopScope(
      onWillPop: () async {
        if (isTraveling) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("Travel mode is active. Back button disabled."),
            ),
          );
          return false;
        }
        return true;
      },
      child: Scaffold(
        body: Stack(
          children: [
            FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: currentLocation ??
                    (_displayLocations.isNotEmpty
                        ? LatLng(
                      _displayLocations[0]['latitude'] as double,
                      _displayLocations[0]['longitude'] as double,
                    )
                        : LatLng(7.4413, 125.8043)),
                initialZoom: 14.0,
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',
                ),
                if (routePoints.isNotEmpty)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: routePoints,
                        strokeWidth: 4.0,
                        color: Colors.blue,
                      ),
                    ],
                  ),
                for (var altRoute in alternativeRoutes)
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: altRoute,
                        strokeWidth: 4.0,
                        color: Colors.green.withOpacity(0.5),
                      ),
                    ],
                  ),
                MarkerLayer(
                  markers: markers,
                ),
              ],
            ),
            // Top overlay: Back button, location name, and recenter.
            Positioned(
              top: 25,
              left: 15,
              right: 15,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.green),
                      onPressed: () {
                        if (isTraveling) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text("Travel mode is active. Back button disabled."),
                            ),
                          );
                        } else {
                          Navigator.of(context).pop();
                        }
                      },
                    ),
                    Expanded(
                      child: Text(
                        _locationName,
                        style: const TextStyle(color: Colors.green, fontSize: 14),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.my_location, color: Colors.blue),
                      onPressed: _recenterMap,
                    ),
                  ],
                ),
              ),
            ),
            // Bottom overlay: Control panel for travel and routing.
            Positioned(
              bottom: screenHeight * 0.02,
              left: screenWidth * 0.05,
              right: screenWidth * 0.05,
              child: Container(
                padding: EdgeInsets.symmetric(
                  vertical: screenHeight * 0.015,
                  horizontal: screenWidth * 0.05,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.grey.shade300),
                  borderRadius: BorderRadius.circular(10.0),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Display target location name if available.
                    if (_targetLocation != null)
                      Text(
                        'Routing to: ${_targetLocationName ?? '(${_targetLocation!.latitude.toStringAsFixed(4)}, ${_targetLocation!.longitude.toStringAsFixed(4)})'}',
                        style: TextStyle(
                          color: Colors.green,
                          fontSize: screenWidth * 0.035,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    if (_targetLocation != null)
                      SizedBox(height: screenHeight * 0.015),
                    // Display the schedule day.
                    Text(
                      'Collection Schedule: ${widget.day}',
                      style: TextStyle(
                        color: Colors.green,
                        fontSize: screenWidth * 0.035,
                        fontWeight: FontWeight.bold,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    SizedBox(height: screenHeight * 0.015),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: GestureDetector(
                            onTap: _toggleGPSTracking,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _isGpsLoading
                                    ? SizedBox(
                                  width: 30,
                                  height: 30,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(Colors.green),
                                  ),
                                )
                                    : Icon(
                                  isTracking ? Icons.gps_fixed : Icons.gps_not_fixed,
                                  color: Colors.green,
                                  size: 30,
                                ),
                                SizedBox(height: 4),
                                Text(
                                  "GPS",
                                  style: TextStyle(
                                      color: Colors.green,
                                      fontSize: screenWidth * 0.035),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: GestureDetector(
                            onTap: () {
                              if (isTraveling) {
                                _stopTravel();
                              } else {
                                _startTravel();
                              }
                            },
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _isTravelLoading
                                    ? SizedBox(
                                  width: 30,
                                  height: 30,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(Colors.green),
                                  ),
                                )
                                    : Icon(
                                  isTraveling ? Icons.stop : Icons.play_arrow,
                                  color: Colors.green,
                                  size: 30,
                                ),
                                SizedBox(height: 4),
                                Text(
                                  isTraveling ? _formatDuration(travelDuration) : "Start Travel",
                                  style: TextStyle(
                                      color: Colors.green,
                                      fontSize: screenWidth * 0.035),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(
                          child: GestureDetector(
                            onTap: _toggleRouting,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _isRouteLoading
                                    ? SizedBox(
                                  width: 30,
                                  height: 30,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(Colors.green),
                                  ),
                                )
                                    : Icon(
                                  Icons.navigation,
                                  color: Colors.green,
                                  size: 30,
                                ),
                                SizedBox(height: 4),
                                Text(
                                  isRoutingStarted ? "Stop Route" : "Start Route",
                                  style: TextStyle(
                                      color: Colors.green,
                                      fontSize: screenWidth * 0.035),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
