//
//  zsign.mm
//  feather
//
//  Created by HAHALOSAH on 5/22/24.
//

#include "zsign.hpp"
#include "common.h"
#include "openssl.h"
#include "macho.h"
#include "bundle.h"
#include "openssl.h"
#include "timer.h"
#include "archive.h"

#include <climits>
#include <ctime>
#include <memory>

#include <openssl/ocsp.h>
#include <openssl/x509.h>
#include <openssl/pem.h>
#include <openssl/bio.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/asn1.h>

extern "C" {

// IPASign v1.3.1 crash fix (patch to the vendored bridge — see
// VENDORED-FROM.txt): the upstream `zsign()` called its completion
// block unconditionally, but Feather's Swift wrapper passes nil when
// the caller gives no completion — and IPASign's certificate path
// calls Zsign.sign with no completion. Invoking a nil block is an
// EXC_BAD_ACCESS: every certificate sign crashed the app AFTER the
// signing work, so the Swift fallback never ran and no signed IPA was
// ever reported. The guard below (plus the C++ exception fence and
// nil-safe string conversion) turns that crash into a plain failure.

/// nil-safe NSString -> std::string. [nil cStringUsingEncoding:]
/// returns NULL, and std::string(NULL) throws -> uncaught C++
/// exception -> std::terminate. Never feed a raw result in.
static std::string SafeNSString(NSString *s) {
	const char *c = s ? [s cStringUsingEncoding:NSUTF8StringEncoding] : NULL;
	return c ? std::string(c) : std::string();
}

bool CheckIfSigned(NSString *filePath) {
	ZTimer gtimer;
	@autoreleasepool {
		std::string filePathStr = SafeNSString(filePath);
		
		ZMachO machO;
		bool initSuccess = machO.Init(filePathStr.c_str());
		if (!initSuccess) {
			gtimer.Print(">>> Failed to initialize ZMachO.");
			return false;
		}
		
		bool success = machO.CheckSignature();
		
		machO.Free();
		
		if (success) {
			gtimer.Print(">>> MachO is signed!");
			return true;
		} else {
			gtimer.Print(">>> MachO is not signed.");
			return false;
		}
	}
}

bool InjectDyLib(NSString *filePath, NSString *dylibPath, bool weakInject) {
	ZTimer gtimer;
	@autoreleasepool {
		std::string filePathStr = SafeNSString(filePath);
		std::string dylibPathStr = SafeNSString(dylibPath);
		
		ZMachO machO;
		bool initSuccess = machO.Init(filePathStr.c_str());
		if (!initSuccess) {
			gtimer.Print(">>> Failed to initialize ZMachO.");
			return false;
		}
		
		bool success = machO.InjectDylib(weakInject, dylibPathStr.c_str());
		
		machO.Free();
		
		if (success) {
			gtimer.Print(">>> Dylib injected successfully!");
			return true;
		} else {
			gtimer.Print(">>> Failed to inject dylib.");
			return false;
		}
	}
}

bool UninstallDylibs(NSString *filePath, NSArray<NSString *> *dylibPathsArray) {
	ZTimer gtimer;
	@autoreleasepool {
		std::string filePathStr = SafeNSString(filePath);
		std::set<std::string> dylibsToRemove;
		
		for (NSString *dylibPath in dylibPathsArray) {
			dylibsToRemove.insert(SafeNSString(dylibPath));
		}
		
		ZMachO machO;
		bool initSuccess = machO.Init(filePathStr.c_str());
		if (!initSuccess) {
			gtimer.Print(">>> Failed to initialize ZMachO.");
			return false;
		}
		
		machO.RemoveDylibs(dylibsToRemove);
		
		machO.Free();
		
		gtimer.Print(">>> Dylibs uninstalled successfully!");
		return true;
	}
}

NSArray<NSString *> *ListDylibs(NSString *filePath) {
	ZTimer gtimer;
	@autoreleasepool {
		NSMutableArray<NSString *> *dylibPathsArray = [NSMutableArray array];
		
		std::string filePathStr = SafeNSString(filePath);
		
		ZMachO machO;
		bool initSuccess = machO.Init(filePathStr.c_str());
		if (!initSuccess) {
			gtimer.Print(">>> Failed to initialize ZMachO.");
			return nil;
		}
		
		std::vector<std::string> dylibPaths = machO.ListDylibs();
		
		if (!dylibPaths.empty()) {
			gtimer.Print(">>> List of dylibs in the Mach-O file:");
			for (const std::string &dylibPath : dylibPaths) {
				NSString *dylibPathStr = [NSString stringWithUTF8String:dylibPath.c_str()];
				[dylibPathsArray addObject:dylibPathStr];
			}
		} else {
			gtimer.Print(">>> No dylibs found in the Mach-O file.");
		}
		
		machO.Free();
		
		return [dylibPathsArray copy];
	}
}

bool ChangeDylibPath(NSString *filePath, NSString *oldPath, NSString *newPath) {
	ZTimer gtimer;
	@autoreleasepool {
		std::string filePathStr = SafeNSString(filePath);
		std::string oldPathStr = SafeNSString(oldPath);
		std::string newPathStr = SafeNSString(newPath);
		
		ZMachO machO;
		bool initSuccess = machO.Init(filePathStr.c_str());
		if (!initSuccess) {
			gtimer.Print(">>> Failed to initialize ZMachO.");
			return false;
		}
		
		bool success = machO.ChangeDylibPath(oldPathStr.c_str(), newPathStr.c_str());
		
		machO.Free();
		
		if (success) {
			gtimer.Print(">>> Dylib path changed successfully!");
			return true;
		} else {
			gtimer.Print(">>> Failed to change dylib path.");
			return false;
		}
	}
}

int zsign(
	NSString *app,
	NSString *prov,
	NSString *key,
	NSString *pass,
	NSString *entitlement,
	NSString *bundleid,
	NSString *displayname,
	NSString *bundleversion,
	bool adhoc,
	bool excludeprovion,
	void(^completionHandler)(BOOL success)
) {
	ZTimer atimer;
	ZTimer gtimer;
	
	bool bForce = true;
	bool bWeakInject = false;
	bool bAdhoc = adhoc;
	bool bSHA256Only = false;
	
	string strCertFile;
	string strPKeyFile;
	string strProvFile;
	string strPassword;
	string strBundleId;
	string strBundleVersion;
	string strDisplayName;
	string strEntitleFile;
	vector<string> arrDylibFiles;
	vector<string> arrDisDylibFiles;
	
	// v1.3.1: nil-safe strings ([nil cStringUsingEncoding:] is NULL
	// and std::string(NULL) throws) and a C++ exception fence —
	// Swift cannot catch a C++ exception, so any throw here (bad
	// allocation, vector out-of-range in the bundle/macho code, ...)
	// would otherwise std::terminate the app instead of failing.
	strPKeyFile = SafeNSString(key);
	strProvFile = SafeNSString(prov);
	strPassword = SafeNSString(pass);
	strEntitleFile = SafeNSString(entitlement);

	strBundleId = SafeNSString(bundleid);
	strDisplayName = SafeNSString(displayname);
	strBundleVersion = SafeNSString(bundleversion);

	string strPath = SafeNSString(app);
	if (!ZFile::IsFileExists(strPath.c_str())) {
		ZLog::ErrorV(">>> Invalid path! %s\n", strPath.c_str());
		return -1;
	}

	try {
		ZSignAsset zsa;
		if (!zsa.Init(strCertFile, strPKeyFile, strProvFile, strEntitleFile, strPassword, bAdhoc, bSHA256Only, false)) {
			return -1;
		}

		bool bEnableCache = true;
		string strFolder = strPath;

		atimer.Reset();
		ZBundle bundle;
		bool bRet = bundle.SignFolder(&zsa, strFolder, strBundleId, strBundleVersion, strDisplayName, arrDylibFiles, arrDisDylibFiles, bForce, bWeakInject, bEnableCache, excludeprovion);
		ZLog::PrintV(">>> Signing:\t%s %s\n", strPath.c_str(), (bAdhoc ? " (Ad-hoc)" : ""));
		atimer.PrintResult(bRet, ">>> Signed %s!", bRet ? "OK" : "Failed");

		// v1.3.1: the completion block is optional — Feather's Swift
		// wrapper passes nil when the caller gives none, and calling
		// a nil block crashes (EXC_BAD_ACCESS). This unconditional
		// call was the v1.3.0 certificate-sign crash: it fired on
		// EVERY sign, after the work, so the Swift fallback never ran.
		if (completionHandler) {
			completionHandler(bRet);
		}

		gtimer.Print(">>> Done.");
		return bRet ? 0 : -1;
	} catch (...) {
		ZLog::Error(">>> zsign: caught a C++ exception — signing failed, not crashing.\n");
		return -1;
	}
}


int checkCert(
	NSString *prov,
	NSString *key,
	NSString *pass,
	void(^completionHandler)(int status, NSDate* expirationDate, NSString *error)
) {
	ZTimer gtimer;

	// v1.3.1: same nil-block crash as zsign() — every error path
	// below invokes completionHandler, so a nil block would crash
	// before any error could be reported. Bail early instead.
	if (!completionHandler) {
		return -1;
	}

	string strCertFile;
	string strPKeyFile;
	string strProvFile;
	string strPassword;
	string strEntitleFile;

	if (!key || !prov || !pass) {
		completionHandler(2, nil, @"One or more required paths or password is missing.");
		return -1;
	}
		
	strPKeyFile = [key cStringUsingEncoding:NSUTF8StringEncoding];
	strProvFile = [prov cStringUsingEncoding:NSUTF8StringEncoding];
	strPassword = [pass cStringUsingEncoding:NSUTF8StringEncoding];

	__block ZSignAsset zsa;
		
	if (!zsa.Init(strCertFile, strPKeyFile, strProvFile, strEntitleFile, strPassword, false, false, false)) {
		completionHandler(2, nil, @"Unable to initialize certificate. Please check your password.");
		return -1;
	}
		
	X509* cert = (X509*)zsa.m_x509Cert;
	if (!cert) {
		completionHandler(2, nil, @"Error loading certificate");
		return -4;
	}
	BIO *brother1;
	unsigned long issuerHash = X509_issuer_name_hash((X509*)cert);
	if (0x817d2f7a == issuerHash) {
		brother1 = BIO_new_mem_buf(ZSignAsset::s_szAppleDevCACert, (int)strlen(ZSignAsset::s_szAppleDevCACert));
	} else if (0x9b16b75c == issuerHash) {
		brother1 = BIO_new_mem_buf(ZSignAsset::s_szAppleDevCACertG3, (int)strlen(ZSignAsset::s_szAppleDevCACertG3));
	} else {
		completionHandler(2, nil, @"Unable to determine issuer of the certificate. It is signed by Apple Developer?");
		return -2;
	}
		
	if (!brother1)
	{
		completionHandler(2, nil, @"Unable to initialize issuer certificate.");
		return -3;
	}
		
	X509 *issuer = PEM_read_bio_X509(brother1, NULL, 0, NULL);
	
	if (!cert || !issuer) {
		completionHandler(2, nil, @"Error loading cert or issuer");
		return -4;
	}
	
	// Extract OCSP URL from cert
	STACK_OF(ACCESS_DESCRIPTION)* aia = (STACK_OF(ACCESS_DESCRIPTION)*)X509_get_ext_d2i((X509*)cert, NID_info_access, 0, 0);
	if (!aia) {
		completionHandler(2, nil, @"No AIA (OCSP) extension found in certificate");
		return -5;
	}
	
	ASN1_IA5STRING* uri = nullptr;
	for (int i = 0; i < sk_ACCESS_DESCRIPTION_num(aia); i++) {
		ACCESS_DESCRIPTION* ad = sk_ACCESS_DESCRIPTION_value(aia, i);
		if (OBJ_obj2nid(ad->method) == NID_ad_OCSP &&
			ad->location->type == GEN_URI) {
			uri = ad->location->d.uniformResourceIdentifier;
			
			break;
		}
	}
	
	if (!uri) {
		completionHandler(2, nil, @"No OCSP URI found in certificate.");
		return -6;
	}
	
	OCSP_REQUEST* req = OCSP_REQUEST_new();
	OCSP_CERTID* cert_id = OCSP_cert_to_id(nullptr, (X509*)cert, issuer);
	OCSP_request_add0_id(req, cert_id);
	cert_id = OCSP_cert_to_id(nullptr, (X509*)cert, issuer);
	unsigned char* der = 0;
	int len = i2d_OCSP_REQUEST(req, &der);
	
	NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithUTF8String:(const char *)uri->data]]];
	[request setHTTPMethod:@"POST"];
	[request setHTTPBody:[NSData dataWithBytes:der length:len]];
	[request setValue:@"application/ocsp-request" forHTTPHeaderField:@"Content-Type"];
	[request setValue:@"application/ocsp-response" forHTTPHeaderField:@"Accept"];
	
	OPENSSL_free(der);
	if (aia) {
		sk_ACCESS_DESCRIPTION_pop_free(aia, ACCESS_DESCRIPTION_free);
	}
	OCSP_REQUEST_free(req);
	X509_free(issuer);
	BIO_free(brother1);
	
	// Read the date before starting the request, so the asynchronous
	// completion does not need a borrowed certificate pointer.
	NSDate *expirationDate = nil;
	const ASN1_TIME *expirationTime = X509_get0_notAfter(cert);
	struct tm expirationComponents = {};
	if (expirationTime && ASN1_TIME_to_tm(expirationTime, &expirationComponents) == 1) {
		NSDateComponents *components = [[NSDateComponents alloc] init];
		components.year = expirationComponents.tm_year + 1900;
		components.month = expirationComponents.tm_mon + 1;
		components.day = expirationComponents.tm_mday;
		components.hour = expirationComponents.tm_hour;
		components.minute = expirationComponents.tm_min;
		components.second = expirationComponents.tm_sec;
		NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
		calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
		expirationDate = [calendar dateFromComponents:components];
	}

	// A copied completion block retains this ID, including on error/cancellation.
	const std::shared_ptr<OCSP_CERTID> responseCertID(cert_id, OCSP_CERTID_free);
	NSURLSession *session = [NSURLSession sharedSession];
	NSURLSessionDataTask *task = [session dataTaskWithRequest:request
		completionHandler:^(NSData * _Nullable data,
			NSURLResponse * _Nullable response,
			NSError * _Nullable error) {
		if (error) {
			completionHandler(2, nil, error.localizedDescription);
			return;
		}

		if (![response isKindOfClass:[NSHTTPURLResponse class]] ||
			[(NSHTTPURLResponse *)response statusCode] != 200 ||
			!data || data.length == 0 || data.length > LONG_MAX) {
			completionHandler(2, nil, @"Invalid response or no data");
			return;
		}

		const unsigned char *respBytes = static_cast<const unsigned char *>(data.bytes);
		const unsigned char *responseEnd = respBytes + data.length;
		// nullptr requests a new object; never pass an uninitialized output pointer.
		std::unique_ptr<OCSP_RESPONSE, decltype(&OCSP_RESPONSE_free)> resp(
			d2i_OCSP_RESPONSE(nullptr, &respBytes, static_cast<long>(data.length)),
			OCSP_RESPONSE_free);
		if (!resp || respBytes != responseEnd) {
			completionHandler(2, nil, @"Unable to decode OCSP response");
			return;
		}
		if (OCSP_response_status(resp.get()) != OCSP_RESPONSE_STATUS_SUCCESSFUL) {
			completionHandler(2, nil, @"OCSP responder returned an error");
			return;
		}

		std::unique_ptr<OCSP_BASICRESP, decltype(&OCSP_BASICRESP_free)> basic(
			OCSP_response_get1_basic(resp.get()), OCSP_BASICRESP_free);
		if (!basic || !responseCertID) {
			completionHandler(2, nil, @"Missing OCSP response details or certificate ID");
			return;
		}

		int status = V_OCSP_CERTSTATUS_UNKNOWN;
		int reason = 0;
		if (OCSP_resp_find_status(basic.get(), responseCertID.get(),
			&status, &reason, nullptr, nullptr, nullptr)) {
			completionHandler(status, expirationDate, nil);
		} else {
			completionHandler(2, expirationDate, @"Certificate not found in OCSP response");
		}
	}];

	[task resume];
	return 1;
}



}
