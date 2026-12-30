// crop OUT < LIST : cuts the cats and dogs out of the pictures named in LIST, as native/faces.m does, into
// OUT/<line>_<nth>.jpg, and prints line, nth, kind, width, height.
#import <Foundation/Foundation.h>
#import <Vision/Vision.h>
#import <ImageIO/ImageIO.h>
static void save(CGImageRef img,CGRect r,NSString*p){ size_t W=CGImageGetWidth(img),H=CGImageGetHeight(img);
 CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB); CGContextRef c=CGBitmapContextCreate(NULL,224,224,8,0,cs,kCGImageAlphaNoneSkipLast); CGColorSpaceRelease(cs);
 CGContextSetRGBFillColor(c,.5,.5,.5,1); CGContextFillRect(c,CGRectMake(0,0,224,224)); CGContextSetInterpolationQuality(c,kCGInterpolationHigh);
 double k=224/r.size.width; CGContextDrawImage(c,CGRectMake(-r.origin.x*k,-r.origin.y*k,W*k,H*k),img); CGImageRef o=CGBitmapContextCreateImage(c); CGContextRelease(c);
 CGImageDestinationRef d=CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:p],CFSTR("public.jpeg"),1,NULL); CGImageDestinationAddImage(d,o,(__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality:@.95}); CGImageDestinationFinalize(d); CFRelease(d); CGImageRelease(o);}
int main(int c,char**v){@autoreleasepool{
 NSString*out=@(v[1]); NSString*all=[[NSString alloc]initWithData:[NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile] encoding:NSUTF8StringEncoding];
 NSArray*L=[[all stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"]; NSLock*mu=[NSLock new];
 NSOperationQueue*q=[NSOperationQueue new]; q.maxConcurrentOperationCount=6; 
 for(NSUInteger n=0;n<L.count;n++)[q addOperationWithBlock:^{@autoreleasepool{
  CGImageSourceRef s=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:L[n]],NULL); if(!s)return;
  CGImageRef img=CGImageSourceCreateThumbnailAtIndex(s,0,(__bridge CFDictionaryRef)@{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(id)kCGImageSourceCreateThumbnailWithTransform:@YES,(id)kCGImageSourceThumbnailMaxPixelSize:@1024}); CFRelease(s); if(!img)return;
  double W=CGImageGetWidth(img),H=CGImageGetHeight(img); VNImageRequestHandler*h=[[VNImageRequestHandler alloc]initWithCGImage:img options:@{}];
  VNRecognizeAnimalsRequest*a=[VNRecognizeAnimalsRequest new];
  [h performRequests:@[a] error:nil];
  NSMutableString*o=[NSMutableString new]; int k=0;
  if(!a.results.count)[o appendFormat:@"%lu -1 none 0 0\n",n];
  for(VNRecognizedObjectObservation*b in a.results){ CGRect r=b.boundingBox; r=CGRectMake(r.origin.x*W,r.origin.y*H,r.size.width*W,r.size.height*H);
   double e=MAX(r.size.width,r.size.height)*1.05; CGRect sq=CGRectMake(CGRectGetMidX(r)-e/2,CGRectGetMidY(r)-e/2,e,e);
   save(img,sq,[out stringByAppendingFormat:@"/%lu_%d.jpg",n,k]);
   [o appendFormat:@"%lu %d %@ %.0f %.0f\n",n,k++,b.labels.firstObject.identifier,r.size.width,r.size.height]; }
  CGImageRelease(img); [mu lock]; printf("%s",o.UTF8String); [mu unlock]; }}];
 [q waitUntilAllOperationsAreFinished];
}return 0;}
