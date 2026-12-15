import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/platform/platform_services.dart';

void main() {
  test('the source folder of a picked font', () {
    expect(
      pickedFolderOf(
        Uri.parse(
          'content://com.android.externalstorage.documents/document/'
          'primary%3AFonts%2FPashto%2FBahij.ttf',
        ),
      ),
      'Pashto',
    );
    expect(
      pickedFolderOf(
        Uri.parse(
          'content://com.android.providers.downloads.documents/document/'
          'raw%3A%2Fstorage%2Femulated%2F0%2FDownload%2FKufi%2Fa.otf',
        ),
      ),
      'Kufi',
    );
    // Opaque ids say nothing about the folder.
    expect(
      pickedFolderOf(
        Uri.parse(
          'content://com.android.providers.downloads.documents/document/msf%3A42',
        ),
      ),
      isNull,
    );
    expect(pickedFolderOf(Uri.file('/home/me/fonts/Arabic/x.ttf')), 'Arabic');
    expect(
      pickedFolderOf(Uri.file('/data/user/0/app/cache/file_picker/1712/x.ttf')),
      isNull,
    );
  });
}
