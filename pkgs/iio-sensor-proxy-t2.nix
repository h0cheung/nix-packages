# Apple T2 Ambient Light Sensor (05AC:8262) millilux scale fix for iio-sensor-proxy.
# Linux hid-sensor-attributes.c falls back to in_illuminance_scale = 1.0 (1000x too high);
# apply the missing 0.001 factor only while the kernel still reports scale >= 0.5.
{
  lib,
  iio-sensor-proxy,
}:

iio-sensor-proxy.overrideAttrs (old: {
  pname = "iio-sensor-proxy-t2";
  postPatch = (old.postPatch or "") + ''
    substituteInPlace src/iio-sensor-proxy.c \
      --replace-fail 'LightReadings *readings = (LightReadings *) readings_data;' \
        'LightReadings *readings = (LightReadings *) readings_data;
      GUdevDevice *als_udev = UDEV_DEVICE_FOR_TYPE(DRIVER_TYPE_LIGHT);
      if (als_udev) {
        const char *als_path = g_udev_device_get_sysfs_path (als_udev);
        if (als_path && strstr (als_path, "0003:05AC:8262.") != NULL) {
          gdouble als_scale = g_udev_device_get_sysfs_attr_as_double (als_udev, "in_illuminance_scale");
          if (als_scale == 0.0 || als_scale >= 0.5)
            readings->level *= 0.001;
        }
      }'
  '';
  meta = (old.meta or { }) // {
    platforms = [ "x86_64-linux" ];
  };
})
