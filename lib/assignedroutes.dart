import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'profile_screen.dart';
import 'mapscreen.dart';

class AssignedRoutes extends StatefulWidget {
  final Map<String, List<Map<String, dynamic>>> schedules;
  final String driverProfileImgUrl;
  final String driverUsername;
  final String driverFullName;
  final String assignedTruck;
  final String truckId; // The truck's Firebase key.
  final String driverId;

  const AssignedRoutes({
    Key? key,
    required this.schedules,
    required this.driverProfileImgUrl,
    required this.driverUsername,
    required this.driverFullName,
    required this.assignedTruck,
    required this.truckId,
    required this.driverId,
  }) : super(key: key);

  @override
  _AssignedRoutesState createState() => _AssignedRoutesState();
}

class _AssignedRoutesState extends State<AssignedRoutes> {
  late Map<String, List<Map<String, dynamic>>> _schedules;
  late String _driverProfileImgUrl;
  final List<String> _daysOrder = [
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
    "Sunday"
  ];

  @override
  void initState() {
    super.initState();
    _schedules = widget.schedules;
    _driverProfileImgUrl = widget.driverProfileImgUrl;
    _refreshData();
  }

  Future<void> _refreshData() async {
    Map<String, List<Map<String, dynamic>>> newSchedules = {};
    // Fetch the truck's schedule from the "trucks" node.
    final trucksSnapshot =
    await FirebaseDatabase.instance.ref().child('trucks').get();

    if (trucksSnapshot.exists) {
      for (var truck in trucksSnapshot.children) {
        if (truck.value is Map) {
          final truckData =
          Map<String, dynamic>.from(truck.value as Map<dynamic, dynamic>);
          // Match by driver's full name (adjust this logic if needed).
          if (truckData['vehicleDriver'] != null &&
              truckData['vehicleDriver'].toString().trim() ==
                  widget.driverFullName) {
            final schedulesData = truckData['schedules'] != null
                ? (truckData['schedules']['days'] as Map?)
                : null;
            if (schedulesData != null) {
              schedulesData.forEach((day, details) {
                if (details is Map && details['places'] is List) {
                  final places = (details['places'] as List<dynamic>)
                      .map<Map<String, dynamic>>((place) {
                    if (place is Map) {
                      return Map<String, dynamic>.from(place);
                    }
                    return <String, dynamic>{};
                  }).toList();
                  newSchedules[day.toString()] = places;
                }
              });
            }
            break; // Found the matching truck.
          }
        }
      }
    }

    // Fetch updated driver profile info (for example, the image URL) from the "drivers" node.
    final driverSnapshot = await FirebaseDatabase.instance
        .ref()
        .child('drivers')
        .child(widget.driverId)
        .get();
    String updatedProfileImgUrl = widget.driverProfileImgUrl;
    if (driverSnapshot.exists) {
      final driverData =
      Map<String, dynamic>.from(driverSnapshot.value as Map<dynamic, dynamic>);
      updatedProfileImgUrl =
          driverData['imageUrl']?.toString().trim() ?? updatedProfileImgUrl;
    }

    await Future.delayed(const Duration(seconds: 1));
    if (!mounted) return;
    setState(() {
      _schedules = newSchedules;
      _driverProfileImgUrl = updatedProfileImgUrl;
    });
  }

  Widget _buildDaySection(String day, List<Map<String, dynamic>> places) {
    return GestureDetector(
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => MapScreen(
              day: day,
              locations: places,
              truckName: widget.assignedTruck.split(' - ').first,
              truckId: widget.truckId,
            ),
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              day,
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 20,
                color: Colors.black,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: Colors.green,
                border: Border.all(color: Colors.grey.shade300),
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.all(12.0),
              child: places.isEmpty
                  ? const Text(
                "No routes available.",
                style: TextStyle(color: Colors.white, fontSize: 16),
              )
                  : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: places.map((place) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4.0),
                    child: Text(
                      place['name'] ?? '',
                      style: const TextStyle(
                          color: Colors.white, fontSize: 16),
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int todayIndex = DateTime.now().weekday - 1;
    final String currentDay = _daysOrder[todayIndex];
    final List<Map<String, dynamic>> todaySchedule =
        _schedules[currentDay] ?? [];
    List<String> upcomingDays = [];
    for (int i = 1; i < 7; i++) {
      int index = (todayIndex + i) % 7;
      upcomingDays.add(_daysOrder[index]);
    }

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        centerTitle: true,
        backgroundColor: Colors.white,
        elevation: 0,
        // Added properties to keep the appbar white when scrolling.
        shadowColor: Colors.transparent,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: Colors.green),
        title: const Text(
          "Assigned Routes",
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: Colors.green,
            fontSize: 24,
          ),
        ),
        actions: [
          IconButton(
            padding: const EdgeInsets.only(right: 16.0),
            icon: CircleAvatar(
              radius: 20,
              backgroundImage: NetworkImage(_driverProfileImgUrl),
              backgroundColor: Colors.grey.shade300,
            ),
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => ProfileScreen(
                    driverId: widget.driverId,
                    driverProfileImgUrl: _driverProfileImgUrl,
                    driverUsername: widget.driverUsername,
                    driverFullName: widget.driverFullName,
                    assignedTruck: widget.assignedTruck,
                    truckId: widget.truckId,
                    schedules: _schedules,
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshData,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                  vertical: 8.0, horizontal: 16.0),
              child: Text(
                "Schedule for Today ($currentDay)",
                style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 22,
                    color: Colors.green),
              ),
            ),
            _buildDaySection(currentDay, todaySchedule),
            const SizedBox(height: 16),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8.0, horizontal: 16.0),
              child: Text(
                "Upcoming Schedule",
                style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 22,
                    color: Colors.green),
              ),
            ),
            ...upcomingDays.map((day) {
              final List<Map<String, dynamic>> scheduleForDay =
                  _schedules[day] ?? [];
              return _buildDaySection(day, scheduleForDay);
            }).toList(),
          ],
        ),
      ),
    );
  }
}
