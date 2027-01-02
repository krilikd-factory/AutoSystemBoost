package asb;

import android.app.job.JobInfo;
import android.net.*;

/* Objects whose constructors differ between the stubs and the framework. */
final class Request {
    static NetworkRequest of(NetworkCapabilities n) { return new NetworkRequest(n); }
    static JobInfo job(NetworkRequest q) { return new JobInfo(q); }
    static NetworkCapabilities caps(JobInfo j) { return j.getRequiredNetwork().networkCapabilities; }
    static NetworkSpecifier specifier() { return new NetworkSpecifier() {}; }
}
